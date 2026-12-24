import Foundation
import XCTest
@testable import AgentSignalsCore

/// CX5, D5, F5: what the recorder keeps of Codex's log. Only a line about a limit, whole words only, and of it only the allowlist's fields: a prompt, a reply or a tool's output never
/// reaches the file, however deep it sits.
final class CodexLimitLineTests: XCTestCase {
  private func line(_ payload: String, type: String = "event_msg") -> Data {
    Data(#"{"timestamp":"2026-11-02T17:00:52.471Z","type":"\#(type)","payload":\#(payload)}"#.utf8)
  }

  /// What the saved line holds: nil when it isn't saved.
  private func saved(_ payload: String, type: String = "event_msg", file: StaticString = #filePath, fileLine: UInt = #line) throws -> [String: Any]? {
    guard let text = CodexRolloutRecordParser.limitLine(line(payload, type: type)) else { return nil }
    let fields = try XCTUnwrap((try JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any], file: file, line: fileLine)
    XCTAssertEqual(fields["timestamp"] as? String, "2026-11-02T17:00:52.471Z", file: file, line: fileLine)
    XCTAssertEqual(fields["type"] as? String, "event_msg", file: file, line: fileLine)
    return try XCTUnwrap(fields["payload"] as? [String: Any], file: file, line: fileLine)
  }

  /// A line that holds a prompt, a reply and a tool's output, at both depths, beside the fields that matter.
  private static let secrets = #""last_agent_message":"SECRET REPLY","output":"SECRET OUTPUT","prompt":"SECRET PROMPT","response":{"last_agent_message":"SECRET NESTED","output":"SECRET NESTED"}"#

  private func assertNoSecrets(_ payload: String, file: StaticString = #filePath, fileLine: UInt = #line) {
    let text = CodexRolloutRecordParser.limitLine(line(payload)) ?? ""
    XCTAssertFalse(text.isEmpty, "not saved", file: file, line: fileLine)
    XCTAssertFalse(text.contains("SECRET"), text, file: file, line: fileLine)
  }

  // MARK: The words

  /// ⟲ F5: the whole word, and Codex's own snake_case words. A word that only holds the letters isn't one.
  func testOnlyTheWholeWordNamesALimit() {
    for text in [
      "limit", "limits", "Limit", "LIMITS", "usage_limit_reached", "rate_limit_exceeded", "usage_limit_exceeded", "usage limit", "rate-limit", "You’ve hit your usage limit.",
      "Heads up, you have less than 5% of your weekly limit left.", "limits: 5", "(limit)",
    ] {
      XCTAssertTrue(CodexRolloutRecordParser.namesALimit(text), text)
    }
    // N6: camelCase and joined words: a renamed word is what the `.other` path is there to catch.
    for text in ["usageLimitExceeded", "rateLimitExceeded", "UsageLimit", "RateLimit", "rateLimits", "ratelimit", "usagelimit", "RATELIMIT", "USAGE_LIMIT", "ratelimit_exceeded", "usagelimits"] {
      XCTAssertTrue(CodexRolloutRecordParser.namesALimit(text), text)
    }
    for text in [
      "unlimited", "delimiter", "ulimit", "ulimit -n 1024", "limited", "limitation", "rlimit_nofile", "other", "context_window_exceeded", "", "Unlimited", "ULIMIT", "Ulimit", "unLimited", "deLimiter", "ratelimiter", "usagelimited", "rateLimited",
    ] {
      XCTAssertFalse(CodexRolloutRecordParser.namesALimit(text), text)
    }
  }

  // MARK: Each kind

  /// An error, a stream error, a warning, a background event: the event kind survives without its free-form words.
  func testAKindThatSpeaksKeepsItsKindOnly() throws {
    for kind in ["error", "stream_error", "warning", "background_event"] {
      let payload = #"{"type":"\#(kind)","message":"You hit your usage limit.","codex_error_info":"usage_limit_exceeded",\#(Self.secrets)}"#
      let kept = try XCTUnwrap(try saved(payload), kind)
      XCTAssertEqual(Set(kept.keys), ["type", "codex_error_info"], kind)
      XCTAssertEqual(kept["codex_error_info"] as? String, "usage_limit_exceeded", kind)
      assertNoSecrets(payload)
      XCTAssertNil(try saved(#"{"type":"\#(kind)","message":"something else","codex_error_info":"other"}"#), "\(kind) names no limit")
      XCTAssertNil(try saved(#"{"type":"\#(kind)"}"#), "\(kind) with no words")
    }
  }

  /// ⟲ F5: a command that merely mentions `ulimit`, a path with `delimiter` in it: no limit.
  func testACommandThatMentionsUlimitIsNoLimit() throws {
    XCTAssertNil(try saved(#"{"type":"background_event","message":"Running ulimit -n 1024 in the sandbox"}"#))
    XCTAssertNil(try saved(#"{"type":"background_event","message":"read delimiter.rs, unlimited retries"}"#))
    XCTAssertNotNil(try saved(#"{"type":"background_event","message":"Waiting for the rate limit to clear"}"#))
  }

  /// ⟲ F5: a failed turn's end only when its error names a limit, by its message or its word, in either form; a clean end never; its reply never.
  func testATurnsEndKeepsOnlyAnErrorThatNamesALimit() throws {
    let usage = #"{"type":"task_complete","turn_id":"00000000-0000-4000-8000-000000000205","error":{"message":"You’ve hit your usage limit.","codex_error_info":"usage_limit_exceeded","detail":"SECRET DETAIL"},\#(Self.secrets)}"#
    let kept = try XCTUnwrap(try saved(usage))
    XCTAssertEqual(Set(kept.keys), ["type", "turn_id", "error"])
    XCTAssertEqual(Set(try XCTUnwrap(kept["error"] as? [String: Any]).keys), ["codex_error_info"])
    assertNoSecrets(usage)
    XCTAssertNotNil(try saved(#"{"type":"task_complete","error":{"message":"m","codex_error_info":"rate_limit_exceeded"}}"#), "by its word")
    let messageOnly = try XCTUnwrap(try saved(#"{"type":"task_complete","error":{"message":"You hit a limit PRIVATE","codex_error_info":"other"}}"#))
    XCTAssertEqual(messageOnly["type"] as? String, "task_complete", "the failed-turn line itself remains as evidence")
    XCTAssertEqual((messageOnly["error"] as? [String: Any])?["codex_error_info"] as? String, "other")
    XCTAssertFalse(String(describing: messageOnly).contains("PRIVATE"))
    XCTAssertNil(try saved(#"{"type":"task_complete","error":{"message":"The stream broke.","codex_error_info":"other"}}"#), "another failure")
    XCTAssertNil(try saved(#"{"type":"task_complete","turn_id":"t","last_agent_message":"my usage limit"}"#), "a clean end, whatever its reply says")
    XCTAssertNil(try saved(#"{"type":"task_complete","error":null,"last_agent_message":"my usage limit"}"#), "a null error")
  }

  /// ⟲ The object form keeps its word and its reset, and nothing else inside it.
  func testTheErrorsObjectFormKeepsItsWordAndItsReset() throws {
    let payload = #"{"type":"task_complete","error":{"message":"m","codex_error_info":{"usage_limit_exceeded":{"resets_at":1793898000,"note":"SECRET NOTE"}}}}"#
    let kept = try XCTUnwrap(try saved(payload))
    let info = try XCTUnwrap((kept["error"] as? [String: Any])?["codex_error_info"] as? [String: [String: Any]])
    XCTAssertEqual(info["usage_limit_exceeded"]?["resets_at"] as? Int, 1_793_898_000)
    assertNoSecrets(payload)
    let line = try XCTUnwrap(CodexRolloutRecordParser.limitLine(line(payload)))
    guard case .turnCompleted(let completion) = CodexRolloutRecordParser.parse(line: Data(line.utf8)).record else { return XCTFail(line) }
    XCTAssertEqual(completion.error?.isUsageLimit, true)
    XCTAssertEqual(completion.error?.resetsAt, Date(timeIntervalSince1970: 1_793_898_000))
  }

  /// ⟲ A token count with a window keeps `rate_limits`' own fields and each window's: no `info`, nothing added inside. One with no window, or none at all, isn't saved.
  func testATokenCountKeepsItsLimitsOnly() throws {
    let payload =
      #"{"type":"token_count","info":{"total_tokens":14,"note":"SECRET INFO"},"rate_limits":{"limit_id":"codex","limit_name":null,"primary":{"used_percent":100.0,"window_minutes":10080,"resets_at":1793898000,"output":"SECRET OUTPUT"},"secondary":null,"credits":null,"individual_limit":null,"spend_control_reached":null,"plan_type":null,"rate_limit_reached_type":null,"note":"SECRET NOTE"},\#(Self.secrets)}"#
    let kept = try XCTUnwrap(try saved(payload))
    XCTAssertEqual(Set(kept.keys), ["type", "rate_limits"])
    let limits = try XCTUnwrap(kept["rate_limits"] as? [String: Any])
    XCTAssertEqual(Set(limits.keys), ["limit_id", "limit_name", "primary", "secondary", "credits", "individual_limit", "spend_control_reached", "plan_type", "rate_limit_reached_type"])
    XCTAssertEqual(Set(try XCTUnwrap(limits["primary"] as? [String: Any]).keys), ["used_percent", "window_minutes", "resets_at"])
    assertNoSecrets(payload)
    XCTAssertNotNil(try saved(#"{"type":"token_count","rate_limits":{"primary":null,"secondary":{"used_percent":1}}}"#), "a second window")
    XCTAssertNotNil(try saved(#"{"type":"token_count","rate_limits":{"primary":null,"secondary":null,"rate_limit_reached_type":"rate_limit_reached"}}"#), "a limit reached")
    XCTAssertNil(try saved(#"{"type":"token_count","rate_limits":{"primary":null,"secondary":null,"rate_limit_reached_type":null}}"#), "no window")
    XCTAssertNil(try saved(#"{"type":"token_count","info":{"total_tokens":14}}"#), "no limits at all")
  }

  /// ⟲ F5: a kind Corc hasn't seen that names a limit: its kind alone, never its payload. A kind that only holds the letters isn't saved.
  func testAnotherKindKeepsItsNameAlone() throws {
    let payload = #"{"type":"rate_limit_recovery_pending","message":"SECRET WORDS","count":3,\#(Self.secrets)}"#
    let kept = try XCTUnwrap(try saved(payload))
    XCTAssertEqual(Set(kept.keys), ["type"])
    XCTAssertEqual(kept["type"] as? String, "rate_limit_recovery_pending")
    assertNoSecrets(payload)
    XCTAssertNil(try saved(#"{"type":"unlimited_thing","message":"x"}"#))
    XCTAssertNil(try saved(#"{"type":"delimiter_found","message":"x"}"#))
    XCTAssertNil(try saved(#"{"type":"something_else","message":"my usage limit"}"#), "words in another kind's payload don't name its kind")
  }

  func testANewLimitEventKeepsOnlyAConstantMarker() throws {
    let payload = #"{"type":"futureLimitWindow_PRIVATE","message":"PRIVATE arbitrary words","extra":{"name":"PRIVATE"}}"#
    let kept = try XCTUnwrap(try saved(payload))
    XCTAssertEqual(kept as? [String: String], ["type": "unrecognized_limit_event"])
    XCTAssertNil(try saved(#"{"type":"futureUnlimitedWindow","message":"limit"}"#))
  }

  /// ⟲ D5: a message or an item never passes, whatever its words. A line that is no event isn't one either.
  func testMessagesAndItemsNeverPass() throws {
    for payload in [
      #"{"type":"user_message","message":"my usage limit"}"#, #"{"type":"agent_message","message":"your limit"}"#, #"{"type":"agent_reasoning","text":"the limit"}"#,
      #"{"type":"item_completed","item":{"type":"UserMessage","text":"my limit"}}"#, #"{"type":"item_started","item":{"text":"my limit"}}"#,
    ] {
      XCTAssertNil(try saved(payload), payload)
    }
    XCTAssertNil(try saved(#"{"type":"message","role":"user","content":[{"type":"input_text","text":"usage_limit_exceeded"}]}"#, type: "response_item"))
    XCTAssertNil(try saved(#"{"type":"rate_limit_recovery_pending"}"#, type: "turn_context"))
    XCTAssertNil(CodexRolloutRecordParser.limitLine(Data("not json about a limit".utf8)))
    XCTAssertNil(CodexRolloutRecordParser.limitLine(Data(#"{"type":"event_msg"}"#.utf8)))
  }

  func testNestedMalformedFieldsAndMessagesCannotLeak() throws {
    let token = #"{"type":"token_count","rate_limits":{"limit_id":"codex-PRIVATE","limit_name":"PRIVATE","primary":{"used_percent":{"memo":"PRIVATE"},"window_minutes":true,"resets_at":["PRIVATE"]},"secondary":{"used_percent":100,"window_minutes":10080,"resets_at":1793898000},"credits":{"has_credits":true,"unlimited":false,"balance":"PRIVATE","extra":{"memo":"PRIVATE"}},"individual_limit":{"memo":"PRIVATE"},"spend_control_reached":"PRIVATE","plan_type":"PRIVATE","rate_limit_reached_type":"rate_limit_reached"}}"#
    let kept = try XCTUnwrap(try saved(token))
    let limits = try XCTUnwrap(kept["rate_limits"] as? [String: Any])
    XCTAssertEqual(limits["rate_limit_reached_type"] as? String, "rate_limit_reached")
    XCTAssertEqual((limits["secondary"] as? [String: Any])?["resets_at"] as? Int, 1_793_898_000)
    XCTAssertEqual(Set((limits["credits"] as? [String: Any])?.keys.map { $0 } ?? []), ["has_credits", "unlimited"])
    XCTAssertFalse(String(describing: kept).contains("PRIVATE"))
    let error = #"{"type":"task_complete","error":{"message":"usage limit PRIVATE","codex_error_info":{"usage_limit_exceeded":{"resets_at":{"memo":"PRIVATE"},"note":"PRIVATE"}}}}"#
    let savedError = try XCTUnwrap(try saved(error))
    XCTAssertFalse(String(describing: savedError).contains("PRIVATE"))
    XCTAssertEqual(((savedError["error"] as? [String: Any])?["codex_error_info"] as? [String: [String: Any]])?["usage_limit_exceeded"]?.count, 0)
    XCTAssertEqual(Set(try XCTUnwrap(try saved(#"{"type":"warning","message":"usage limit PRIVATE"}"#)).keys), ["type"])
  }

  func testUnknownStringsAreNotSavedUnderKnownPaths() throws {
    let token = #"{"type":"token_count","rate_limits":{"primary":{"used_percent":100,"resets_at":1793898000},"rate_limit_reached_type":"limit PRIVATE","plan_type":"PRIVATE","credits":"PRIVATE"}}"#
    let kept = try XCTUnwrap(try saved(token))
    XCTAssertFalse(String(describing: kept).contains("PRIVATE"))
    let error = #"{"type":"error","message":"usage limit PRIVATE","codex_error_info":"limit PRIVATE"}"#
    XCTAssertEqual(try saved(error)?["codex_error_info"] as? String, "unrecognized_limit_error")
  }

  func testUnknownLimitErrorsKeepOnlyTheirMarkerAndAValidatedReset() throws {
    for (reset, expectedDate) in [("1793898000", Date(timeIntervalSince1970: 1_793_898_000)), ("true", nil), ("-1", nil), (#"{"note":"PRIVATE"}"#, nil)] {
      let payload = #"{"type":"task_complete","error":{"codex_error_info":{"quota_limit_PRIVATE":{"resets_at":\#(reset),"note":"PRIVATE"}}}}"#
      let output = try XCTUnwrap(CodexRolloutRecordParser.limitLine(line(payload)))
      XCTAssertFalse(output.contains("PRIVATE"))
      guard case .turnCompleted(let end) = CodexRolloutRecordParser.parse(line: Data(output.utf8)).record else { return XCTFail(output) }
      XCTAssertEqual(end.error?.kind, "unrecognized_limit_error")
      XCTAssertEqual(end.error?.resetsAt, expectedDate)
    }
    let unknownWord = #"{"type":"task_complete","error":{"codex_error_info":"account_limit_PRIVATE"}}"#
    let wordError = try XCTUnwrap(try saved(unknownWord)?["error"] as? [String: String])
    XCTAssertEqual(wordError["codex_error_info"], "unrecognized_limit_error")
  }

  func testAMessageCanSelectAnUnfamiliarReasonThatDoesNotItselfNameALimit() throws {
    for reason in [#""quota_exhausted_PRIVATE""#, #"{"quota_exhausted_PRIVATE":{"resets_at":1893898000,"note":"PRIVATE"}}"#] {
      let payload = #"{"type":"task_complete","error":{"message":"usage limit PRIVATE","codex_error_info":\#(reason)}}"#
      let output = try XCTUnwrap(CodexRolloutRecordParser.limitLine(line(payload)))
      XCTAssertFalse(output.contains("PRIVATE"))
      guard case .turnCompleted(let end) = CodexRolloutRecordParser.parse(line: Data(output.utf8)).record else { return XCTFail(output) }
      XCTAssertEqual(end.error?.kind, "unrecognized_limit_error")
      XCTAssertEqual(end.error?.resetsAt, reason.hasPrefix("{") ? Date(timeIntervalSince1970: 1_893_898_000) : nil)
    }
    let ordinary = #"{"type":"task_complete","error":{"message":"failed","codex_error_info":{"quota_exhausted_PRIVATE":{"resets_at":1893898000}}}}"#
    XCTAssertNil(CodexRolloutRecordParser.limitLine(line(ordinary)))
  }

  func testOnlyAWholeTimestampIsRetainedAndKeepsItsPrecision() throws {
    for stamp in ["2026-11-02T17:00:52.471Z PRIVATE", "2026-11-02T11:00:52.471234-06:00", "2026-11-02T17:00:52Z"] {
      let input = try JSONSerialization.data(withJSONObject: [
        "timestamp": stamp, "type": "event_msg", "payload": ["type": "error", "message": "usage limit"]])
      let text = try XCTUnwrap(CodexRolloutRecordParser.limitLine(input))
      let record = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
      XCTAssertEqual(record["timestamp"] as? String, stamp.hasSuffix("PRIVATE") ? nil : stamp)
    }
  }

  func testUnknownReachedReasonWithoutAWindowRemainsALimitReport() throws {
    let token = #"{"type":"token_count","rate_limits":{"rate_limit_reached_type":"PRIVATE reason","plan_type":"PRIVATE plan","limit_id":"PRIVATE id","limit_name":"PRIVATE name","individual_limit":{"memo":"PRIVATE memo"}}}"#
    let output = try XCTUnwrap(CodexRolloutRecordParser.limitLine(line(token)))
    XCTAssertFalse(output.contains("PRIVATE"))
    let kept = try XCTUnwrap(try saved(token)?["rate_limits"] as? [String: Any])
    XCTAssertEqual(kept["rate_limit_reached_type"] as? String, "unrecognized")
    XCTAssertEqual(kept["plan_type"] as? String, "unrecognized")
    XCTAssertEqual(kept["limit_id"] as? String, "<redacted>")
    XCTAssertEqual(kept["limit_name"] as? String, "<redacted>")
    XCTAssertEqual((kept["individual_limit"] as? [String: Any])?.count, 0)
    let record = CodexRolloutRecordParser.parse(line: Data(output.utf8))
    let signal = record.signal(generation: 1, subscription: .codexPersonal, receivedAt: Date())
    guard case .limitReported(let hit)? = signal?.kind else { return XCTFail("report was lost") }
    XCTAssertEqual(hit.window, .unknown)
    XCTAssertNil(hit.resetsAt)
  }

  func testKnownPlansAndNullMetadataSurviveWithoutInventingAHit() throws {
    for plan in ["free", "plus", "team", "edu_plus", "unknown"] {
      let token = #"{"type":"token_count","rate_limits":{"primary":{"used_percent":42},"plan_type":"\#(plan)","limit_id":null,"individual_limit":null,"rate_limit_reached_type":null}}"#
      let kept = try XCTUnwrap(try saved(token)?["rate_limits"] as? [String: Any])
      XCTAssertEqual(kept["plan_type"] as? String, plan)
      XCTAssertTrue(kept["limit_id"] is NSNull)
      XCTAssertTrue(kept["individual_limit"] is NSNull)
      let output = try XCTUnwrap(CodexRolloutRecordParser.limitLine(line(token)))
      let record = CodexRolloutRecordParser.parse(line: Data(output.utf8))
      XCTAssertNil(record.signal(generation: 1, subscription: .codexPersonal, receivedAt: Date()))
    }
  }

  func testSupportedReasonsAndErrorKindsKeepTheirExactWords() throws {
    for reason in ["rate_limit_reached", "workspace_owner_credits_depleted", "workspace_member_credits_depleted",
      "workspace_owner_usage_limit_reached", "workspace_member_usage_limit_reached"] {
      let kept = try XCTUnwrap(try saved(#"{"type":"token_count","rate_limits":{"rate_limit_reached_type":"\#(reason)"}}"#))
      XCTAssertEqual((kept["rate_limits"] as? [String: Any])?["rate_limit_reached_type"] as? String, reason)
    }
    for kind in ["usage_limit_exceeded", "rate_limit_exceeded"] {
      let kept = try XCTUnwrap(try saved(#"{"type":"task_complete","error":{"codex_error_info":"\#(kind)","message":"PRIVATE limit"}}"#))
      XCTAssertEqual((kept["error"] as? [String: Any])?["codex_error_info"] as? String, kind)
      XCTAssertFalse(String(describing: kept).contains("PRIVATE"))
    }
  }

  func testHistoricalAndCurrentShapesRoundTrip() throws {
    let oldURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .appendingPathComponent("Fixtures/codex/c0b-rollout-turns.jsonl")
    let oldLines = try Data(contentsOf: oldURL).split(separator: 0x0A)
    let old = try XCTUnwrap(oldLines.compactMap { CodexRolloutRecordParser.limitLine(Data($0)) }.first)
    let oldFields = try XCTUnwrap((try JSONSerialization.jsonObject(with: Data(old.utf8))) as? [String: Any])
    let oldLimits = try XCTUnwrap((oldFields["payload"] as? [String: Any])?["rate_limits"] as? [String: Any])
    XCTAssertEqual(oldLimits["plan_type"] as? String, "pro")
    XCTAssertEqual((oldLimits["credits"] as? [String: Any])?["has_credits"] as? Bool, true)
    XCTAssertNil((oldLimits["credits"] as? [String: Any])?["balance"])
    guard case .tokenCount(let oldCount) = CodexRolloutRecordParser.parse(line: Data(old.utf8)).record else { return XCTFail(old) }
    XCTAssertEqual(oldCount.rateLimits?.primary?.windowMinutes, 10_080)
    XCTAssertNotNil(oldCount.rateLimits?.primary?.resetsAt)

    for fixture in ["rate-limit-hit.synthetic.jsonl", "cx5-0164-limit-records.jsonl"] {
      let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/codex/")
        .appendingPathComponent(fixture)
      let data = try Data(contentsOf: url)
      let lines = data.split(separator: 0x0A).compactMap { CodexRolloutRecordParser.limitLine(Data($0)) }
      XCTAssertTrue(lines.contains { $0.contains("usage_limit_exceeded") }, fixture)
      XCTAssertTrue(lines.contains { $0.contains("\"resets_at\"") }, fixture)
      XCTAssertFalse(lines.contains { $0.contains("\"message\"") }, fixture)
      XCTAssertFalse(lines.contains { $0.contains("\"balance\"") }, fixture)
      let parsed = lines.map { CodexRolloutRecordParser.parse(line: Data($0.utf8)).record }
      XCTAssertTrue(parsed.contains {
        if case .tokenCount(let count) = $0 { return count.rateLimits?.primary?.usedPercent == 100 && count.rateLimits?.primary?.resetsAt != nil }
        return false
      }, fixture)
      XCTAssertTrue(parsed.contains {
        if case .turnCompleted(let completion) = $0 { return completion.error?.kind == "usage_limit_exceeded" }
        return false
      }, fixture)
    }
  }
}
