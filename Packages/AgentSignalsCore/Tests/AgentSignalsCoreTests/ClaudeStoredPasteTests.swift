import Foundation
import XCTest
@testable import AgentSignalsCore

/// V1i S2 (Claude 2.1.295, `docs/evidence/v1i-claude-paste-chars-2026-10-09.md`): what Claude stores from
/// CommandOS's real framed bodies — `claude/v1i-stored-prompts-2.1.295.jsonl` (the evidence's
/// `stored-prompts.jsonl`) — and the bodies as sent, `claude/v1i-sent-bodies-2.1.295.jsonl` (from its
/// `paste-matrix.json`). Two of Claude's edits broke the size count, both fail closed:
///
/// - a TAB right before a combining mark: Claude turns the TAB into 4 spaces and the mark joins the last
///   one. The size now counts as if each TAB were a space, for the sender and the checker alike;
/// - `<pasted_content` in the text: a wrapper account escapes it as `<\pasted_content`. The sanitizer now
///   writes it that way itself, and Claude leaves an escaped tag alone.
///
/// The stored records carry the sizes of the sender they were made with; today's sender gives each the
/// size its record matches. A body that lost a character still never counts.
final class ClaudeStoredPasteTests: XCTestCase {
  private struct Stored {
    let name: String
    let run: String
    let prompt: String
    let wire: String
    let nonce: String
  }

  private struct Sent {
    let body: String
    let isSanitized: Bool
  }

  private func stored() throws -> [Stored] {
    try Fixture.lines("claude/v1i-stored-prompts-2.1.295.jsonl").map { raw in
      let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: raw) as? [String: Any])
      let prompt = try XCTUnwrap(object["stored_prompt"] as? String)
      return Stored(
        name: try XCTUnwrap(object["case"] as? String), run: try XCTUnwrap(object["run"] as? String), prompt: prompt,
        wire: try XCTUnwrap(Self.marker(after: "CommandOS message ", in: prompt)),
        nonce: try XCTUnwrap(Self.marker(after: "CommandOS body ", in: prompt)))
    }
  }

  /// Each case's body as sent: the text between its frame lines.
  private func sent() throws -> [String: Sent] {
    var bodies: [String: Sent] = [:]
    for raw in try Fixture.lines("claude/v1i-sent-bodies-2.1.295.jsonl") {
      let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: raw) as? [String: Any])
      let framed = try XCTUnwrap(object["framed_body_sent"] as? String)
      let start = try XCTUnwrap(framed.range(of: "characters)\n")).upperBound
      let end = try XCTUnwrap(framed.range(of: "\nCommandOS body ", options: .backwards)).lowerBound
      bodies[try XCTUnwrap(object["case"] as? String)] = Sent(
        body: String(framed[start..<end]), isSanitized: try XCTUnwrap(object["through_sanitizer"] as? Bool))
    }
    return bodies
  }

  private static func marker(after words: String, in text: String) -> String? {
    guard let range = text.range(of: words) else { return nil }
    return String(text[range.upperBound...].prefix { $0.isHexDigit })
  }

  /// The body today's sender sends for `sent`: cleaned again (cleaning twice changes nothing but what the
  /// sanitizer added since: the paste-tag escape) unless the case skipped the sanitizer on purpose.
  private func todays(_ sent: Sent) throws -> String {
    sent.isSanitized ? try PromptSanitizer.sanitizeBody(sent.body).get().text : sent.body
  }

  /// `record` with its start line's size replaced by `size`.
  private func reframed(_ record: Stored, size: Int) throws -> String {
    let range = try XCTUnwrap(record.prompt.range(of: #"starts \([0-9]+ non-space"#, options: .regularExpression))
    return record.prompt.replacingCharacters(in: range, with: "starts (\(size) non-space")
  }

  private func isDelivered(_ record: String, _ stored: Stored) -> Bool {
    let found = PromptMarkers.markers(in: record)
    return found.contains(stored.wire) && found.contains(stored.nonce)
  }

  /// ⟲ Every stored prompt of the probe — the live account's, wrapped or inline, and the logged-out ones —
  /// reads delivered with the size today's sender gives its body. With the old count, `mark` and
  /// `mixed3k` (a TAB before a combining mark), `pctag` and `pctag-1l` (the escape) read unconfirmed.
  func testEveryStoredPromptCountsAsTodaysSenderFramesIt() throws {
    let all = try stored()
    let bodies = try sent()
    XCTAssertEqual(all.count, 27, "the fixture moved")
    for record in all {
      let body = try XCTUnwrap(bodies[record.name], record.name)
      let size = BodyFrame.size(of: try todays(body))
      XCTAssertTrue(isDelivered(try reframed(record, size: size), record), "\(record.name) (\(record.run))")
    }
  }

  /// ⟲ The sanitizer writes the paste tag the way Claude stored it on the wrapper account: today's body
  /// for `pctag` and `pctag-1l` is in the stored prompt as it is, every `<\` included. (The evidence wrote
  /// every 4-hex tag id in the stored prompts as `XXXX`, the body's own `abcd` too.)
  func testTodaysBodyHoldsThePasteTagAsClaudeStoresIt() throws {
    let bodies = try sent()
    for record in try stored() where record.name.hasPrefix("pctag") {
      let body = try todays(try XCTUnwrap(bodies[record.name]))
      XCTAssertTrue(body.contains(#"<\pasted_content"#), record.name)
      XCTAssertTrue(record.prompt.contains(body.replacingOccurrences(of: #"id="abcd""#, with: #"id="XXXX""#)), record.name)
    }
  }

  /// ⟲ A cut body never counts: the stored `mark`, `mixed3k`, `pctag` and `pctag-1l` bodies, framed with
  /// today's size, with any one non-space character taken out — an escape's `\` too — never read
  /// delivered.
  func testAStoredBodyMissingAnyCharacterNeverReadsDelivered() throws {
    let bodies = try sent()
    for record in try stored() where ["mark", "mixed3k", "pctag", "pctag-1l"].contains(record.name) {
      let size = BodyFrame.size(of: try todays(try XCTUnwrap(bodies[record.name])))
      let prompt = try reframed(record, size: size)
      XCTAssertTrue(isDelivered(prompt, record), record.name)
      let start = try XCTUnwrap(prompt.range(of: "characters)\n")).upperBound
      let end = try XCTUnwrap(prompt.range(of: "\nCommandOS body \(record.nonce) ends")).lowerBound
      var cuts = 0
      var index = start
      while index < end {
        let next = prompt.index(after: index)
        if !prompt[index].isWhitespace {
          let cut = String(prompt[..<index]) + String(prompt[next...])
          XCTAssertFalse(isDelivered(cut, record), "\(record.name): without \(prompt[index]) at \(cuts)")
          cuts += 1
        }
        index = next
      }
      XCTAssertGreaterThan(cuts, 3, record.name)
    }
  }

  /// ⟲ The tag, opening or closing, in any case and with `-` or `_`, is escaped once: cleaning twice
  /// changes nothing, and a tag already escaped stays as it is.
  func testTheSanitizerEscapesThePasteTagOnce() throws {
    let text = #"the <pasted_content id="abcd"> and </PASTED-content> and <\pasted_content> tags"#
    let once = try PromptSanitizer.sanitizeBody(text).get().text
    XCTAssertEqual(once, #"the <\pasted_content id="abcd"> and <\/PASTED-content> and <\pasted_content> tags"#)
    XCTAssertEqual(try PromptSanitizer.sanitizeBody(once).get().text, once)
    XCTAssertEqual(try PromptSanitizer.sanitizeBody("a <b> pasted_content </c>").get().text, "a <b> pasted_content </c>")
  }

  /// ⟲ The sender counts a TAB before a combining mark as Claude stores it: whether the TAB arrives as
  /// 4 spaces (Claude) or as itself (a CLI that keeps it), the body is whole.
  func testTheSenderCountsATabBeforeAMarkAsClaudeStoresIt() throws {
    XCTAssertEqual(BodyFrame.size(of: "tab\t\u{301}mark"), 7)
    let body = try LegacyWords.framing(try PromptSanitizer.sanitizeBody("tab\t\u{301}mark\nok").get(), nonce: "0000beef0000beef")
      .get().text
    let line = try LegacyWords.preface(id: "c0b2a1b2c3d4e5f6", sender: "claude·peer").get().text
    for record in [line + body, line + body.replacingOccurrences(of: "\t", with: "    ")] {
      XCTAssertTrue(PromptMarkers.markers(in: record).contains("0000beef0000beef"), record)
    }
  }
}
