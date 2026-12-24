import XCTest
@testable import AgentSignalsCore

/// S1 #11 — message-id and nonce matching in prompts and replies (A11): whole 8+ hex markers in the
/// `UserPromptSubmit` prompt, transcript user records and Codex rollout user messages.
final class PromptMarkersTests: XCTestCase {
  /// ⟲ A marker is found in the header, after a dash, and inside Claude's `<pasted_content>` wrapper.
  func testMarkersAreFoundWhereTheWireTextPutsThem() {
    let prompt = "[Corc message 1a2b3c4d from a1] read below\n\n<pasted_content id=\"903a\">\nbody msg-0000beef\n</pasted_content id=\"903a\">\n"
    XCTAssertEqual(PromptMarkers.markers(in: prompt), ["1a2b3c4d", "0000beef"])
  }

  /// ⟲ Whole tokens only: an id never matches inside a longer hex run or a word.
  func testMarkersMatchWholeTokensOnly() {
    XCTAssertFalse(PromptMarkers.contains("1a2b3c4d", in: "commit 1a2b3c4d5e6f deployed"))
    XCTAssertFalse(PromptMarkers.contains("1a2b3c4d", in: "x1a2b3c4d"))
    XCTAssertTrue(PromptMarkers.contains("1a2b3c4d", in: "(1a2b3c4d)"))
    XCTAssertTrue(PromptMarkers.contains("1A2B3C4D", in: "id 1a2b3c4d"))
  }

  /// ⟲ Under 8 hex digits is not a marker (Claude's 4-hex paste-tag ids); over 64 is not either.
  func testMarkerLengthBounds() {
    XCTAssertEqual(PromptMarkers.markers(in: "903a 1234567 12345678"), ["12345678"])
    XCTAssertEqual(PromptMarkers.markers(in: String(repeating: "a", count: 65)), [])
    XCTAssertFalse(PromptMarkers.isValid("1234567"))
    XCTAssertFalse(PromptMarkers.isValid("1234567g"))
    XCTAssertTrue(PromptMarkers.isValid("0123456789abcdef"))
  }

  func testMarkersAreDistinctAndCapped() {
    XCTAssertEqual(PromptMarkers.markers(in: "aaaaaaaa AAAAAAAA bbbbbbbb cccccccc", limit: 2), ["aaaaaaaa", "bbbbbbbb"])
  }

  // MARK: Recorded-prompt check (circuit breaker)

  private let written = Clock.at(10)

  /// ⟲ A11: delivered = a prompt record with the marker, after the write.
  func testRecordedWhenThePromptHoldsTheMarker() {
    let signals = [signal(.promptSubmitted(promptID: "p", markers: ["1a2b3c4d"]), at: 10.2)]
    XCTAssertEqual(
      PromptRecordCheck.check(markers: ["1a2b3c4d"], writtenAt: written, signals: signals, now: Clock.at(10.3)),
      .recorded(at: Clock.at(10.2)))
  }

  /// ⟲ Review #4d: a message is delivered only when ONE record holds both the preface id and the
  /// body nonce — the preface alone (a swallowed body) is not a delivery.
  func testDeliveryNeedsBothMarkersInOneRecord() {
    let both = ["1a2b3c4d", "0000beef0000beef"]
    let prefaceOnly = [signal(.promptSubmitted(promptID: "p", markers: ["1a2b3c4d"]), at: 10.2)]
    XCTAssertEqual(PromptRecordCheck.check(markers: both, writtenAt: written, signals: prefaceOnly, now: Clock.at(16)), .unconfirmed)
    let split = prefaceOnly + [signal(.promptSubmitted(promptID: "q", markers: ["0000beef0000beef"]), at: 10.3)]
    XCTAssertEqual(PromptRecordCheck.check(markers: both, writtenAt: written, signals: split, now: Clock.at(16)), .unconfirmed)
    let whole = [signal(.promptSubmitted(promptID: "p", markers: ["1a2b3c4d", "0000beef0000beef"]), at: 10.2)]
    XCTAssertEqual(PromptRecordCheck.check(markers: both, writtenAt: written, signals: whole, now: Clock.at(16)), .recorded(at: Clock.at(10.2)))
  }

  /// ⟲ A11: a turn start without the marker (a background task) is not a delivery.
  func testATurnStartWithoutTheMarkerIsNotADelivery() {
    let signals = [
      signal(.promptSubmitted(promptID: "p", markers: []), at: 10.2), signal(.turnStarted(), at: 10.3),
      signal(.promptSubmitted(promptID: "q", markers: ["1a2b3c4d"]), at: 9),
    ]
    XCTAssertEqual(PromptRecordCheck.check(markers: ["1a2b3c4d"], writtenAt: written, signals: signals, now: Clock.at(12)), .waiting)
  }

  /// ⟲ Not recorded within 5 s → unconfirmed (the breaker opens); a Codex rollout record counts too.
  func testUnconfirmedAfterTheWindow() {
    XCTAssertEqual(PromptRecordCheck.check(markers: ["1a2b3c4d"], writtenAt: written, signals: [], now: Clock.at(15)), .unconfirmed)
    let codex = [signal(.promptRecorded(markers: ["1a2b3c4d"]), at: 16)]
    XCTAssertEqual(
      PromptRecordCheck.check(markers: ["1a2b3c4d"], writtenAt: written, signals: codex, now: Clock.at(17)),
      .recorded(at: Clock.at(16)))
  }

  func testAnInvalidMarkerIsNeverRecorded() {
    let signals = [signal(.promptSubmitted(promptID: "p", markers: ["abc"]), at: 10.2)]
    XCTAssertEqual(PromptRecordCheck.check(markers: ["abc"], writtenAt: written, signals: signals, now: Clock.at(10.3)), .unconfirmed)
  }
}
