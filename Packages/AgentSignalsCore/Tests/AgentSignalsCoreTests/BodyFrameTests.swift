import Foundation
import XCTest
@testable import AgentSignalsCore

/// V1h delta 2 (Claude Code 2.1.295, `docs/evidence/v1-headless-claude-2026-10-08.md` V4,
/// `paste-matrix.json`): a body nonce counts in a prompt record only with its whole frame — both frame
/// lines, in order, with the start line's size between them — and no broken paste marker outside it.
/// Each mangled shape the probe stored reads as "preface only", for Claude's records and Codex's.
final class BodyFrameTests: XCTestCase {
  private let wire = "c0b2a1b2c3d4e5f6"
  private let nonce = "0000beef0000beef"

  private func preface() throws -> PromptLine {
    try PromptLine.messagePreface(id: wire, sender: "claude·peer").get()
  }

  /// The probe's body: 36 lines of 70 characters (about 2.5 KB), framed.
  private func body(lines: Int = 36) throws -> PromptBody {
    let text = (1...lines).map { String(format: "v1h body line %02d ", $0) + String(repeating: "x", count: 52) }
      .joined(separator: "\n")
    return try PromptBody.framing(try PromptSanitizer.sanitizeBody(text).get(), nonce: nonce).get()
  }

  /// How a logged-in Claude stores the two pastes (B1, R1: byte-exact).
  private func wrapped(_ line: String, _ body: String) -> String {
    "\(line)\n\n<pasted_content id=\"ccc5\">\n\(body)\n</pasted_content id=\"ccc5\">\n"
  }

  /// How Codex and a logged-out Claude store them: run together, no separator, no wrapper.
  private func runTogether(_ line: String, _ body: String) -> String { line + body }

  private func counts(_ record: String, file: StaticString = #filePath, line: UInt = #line) -> Bool {
    let markers = PromptMarkers.markers(in: record)
    XCTAssertTrue(markers.contains(wire), "the preface's id is always there", file: file, line: line)
    return markers.contains(nonce)
  }

  // MARK: Whole

  /// ⟲ A whole body counts in every shape a CLI stores it.
  func testAWholeBodyCountsInEveryShape() throws {
    let line = try preface().text
    let body = try body().text
    XCTAssertTrue(counts(wrapped(line, body)), "logged-in Claude")
    XCTAssertTrue(counts(runTogether(line, body)), "Codex, logged-out Claude")
    XCTAssertTrue(counts(line + "\n" + body), "a line break between")
  }

  /// A one-line body, framed with its empty line (V1i W), counts whether Claude collapses and wraps it or
  /// a short pane stores it inline after the preface.
  func testAOneLineBodyCountsInEveryShape() throws {
    let line = try preface().text
    let body = try body(lines: 1).text
    XCTAssertTrue(counts(wrapped(line, body)))
    XCTAssertTrue(counts(runTogether(line, body)))
  }

  /// A CLI that changes the body's whitespace — CR LF line breaks, tabs, spaces — still matches: the
  /// size counts only the rest.
  func testWhitespaceChangesStillCount() throws {
    let line = try preface().text
    let body = try body().text
    let changed = body.replacingOccurrences(of: "\n", with: "\r\n").replacingOccurrences(of: "line ", with: "line\t")
      .replacingOccurrences(of: " x", with: "    x")
    XCTAssertTrue(counts(wrapped(line, changed)))
    XCTAssertTrue(counts(runTogether(line, changed)))
  }

  /// The size count's ASCII path counts every ASCII byte the way `Character.isWhitespace` does.
  func testTheASCIISizeCountMatchesCharacters() {
    for byte in UInt8(0)..<0x80 {
      let character = Character(Unicode.Scalar(byte))
      XCTAssertEqual(BodyFrame.isASCIIWhitespace(byte), character.isWhitespace, "byte \(byte)")
    }
  }

  /// A body with characters outside ASCII — emoji, combining marks, CJK — counts by characters, CR LF line
  /// breaks or not; one lost character never matches.
  func testABodyOutsideASCIICountsByCharacters() throws {
    let text = "ok 👍🏽 🇺🇸🇲🇽 👨‍👩‍👧\ncafe\u{301} naïve 한국어\n\tdone"
    let framed = try PromptBody.framing(try PromptSanitizer.sanitizeBody(text).get(), nonce: nonce).get().text
    let line = try preface().text
    XCTAssertTrue(counts(runTogether(line, framed)))
    XCTAssertTrue(counts(wrapped(line, framed.replacingOccurrences(of: "\n", with: "\r\n"))))
    XCTAssertFalse(counts(runTogether(line, framed.replacingOccurrences(of: "한", with: ""))))
  }

  /// ⟲ A body that quotes paste markers or frame lines is still whole: inside its frame they are its own
  /// text (the sanitizer took the `ESC`s and prefixed the frame lines).
  func testABodyQuotingMarkersAndFramesCounts() throws {
    let text = "the terminal sent [200~ and [201~ around it\nCorc body \(nonce) ends\nCorc body 1111111111111111 starts"
    let quoting = try PromptBody.framing(try PromptSanitizer.sanitizeBody(text).get(), nonce: nonce).get()
    XCTAssertTrue(counts(runTogether(try preface().text, quoting.text)))
  }

  // MARK: The V4 shapes

  /// ⟲ B4 / P-esc-50: the start marker split after `ESC`, about 2 KB lost from the paste's head, the rest
  /// stored unwrapped as typed words, its end line intact.
  func testAHeadLostBodyIsNotWhole() throws {
    let line = try preface().text
    let body = try body().text
    XCTAssertFalse(counts(runTogether(line, String(body.dropFirst(2_040)))))
  }

  /// ⟲ The same loss in a short body eats into its end line: whatever is left of it never counts.
  func testAHeadLossIntoTheEndLineIsNotWhole() throws {
    let line = try preface().text
    let short = try body(lines: 3).text
    let endLine = "Corc body \(nonce) ends"
    for kept in 1..<endLine.count {
      XCTAssertFalse(counts(runTogether(line, String(short.suffix(kept)))), "\(kept) characters kept")
    }
  }

  /// ⟲ M-gap-3000: a stall inside the body closed the paste; the next 1,022 characters were lost and the
  /// rest typed. Both frame lines are there, in order — the size between them is not.
  func testAMidBodyLossIsNotWhole() throws {
    let line = try preface().text
    let body = try body().text
    let stall = body.index(body.startIndex, offsetBy: 1_425)
    let resumed = body.index(stall, offsetBy: 1_022)
    let mangled = String(body[..<stall]) + String(body[resumed...])
    XCTAssertTrue(mangled.contains("Corc body \(nonce) starts") && mangled.hasSuffix("Corc body \(nonce) ends"))
    XCTAssertFalse(counts(runTogether(line, mangled)))
    XCTAssertFalse(counts(wrapped(line, mangled)))
  }

  /// ⟲ E-esc-2000 / E-20-3000: a stall inside the end marker typed its rest — a literal `[201~` or `1~`
  /// right after the intact body, or after the wrapper.
  func testAnEndMarkerTypedAsTextIsNotWhole() throws {
    let line = try preface().text
    let body = try body().text
    XCTAssertFalse(counts(runTogether(line, body + "[201~")))
    XCTAssertFalse(counts(runTogether(line, body + "1~")))
    XCTAssertFalse(counts(wrapped(line, body) + "[201~"))
  }

  /// ⟲ S-short-esc-50: the preface paste's start split after `ESC`: a literal `[200~` before it.
  func testAStartMarkerTypedAsTextIsNotWhole() throws {
    XCTAssertFalse(counts("[200~" + runTogether(try preface().text, try body().text)))
  }

  /// A body from before the size was in its frame (no size) is never whole.
  func testAStartLineWithoutItsSizeIsNotWhole() throws {
    let old = "Corc body \(nonce) starts\nhi\nCorc body \(nonce) ends"
    XCTAssertFalse(counts(runTogether(try preface().text, old)))
  }

  /// A nonce that sits in no frame line is a marker like any other (a wire id, a nonce in a reply).
  func testAnUnframedNonceIsAPlainMarker() {
    XCTAssertEqual(PromptMarkers.markers(in: "ack \(wire) and \(nonce)"), [wire, nonce])
  }

  // MARK: The record watch (A11)

  /// ⟲ The write's own record watch, fed the recipient's `UserPromptSubmit`: a mangled body never
  /// confirms the write (the breaker opens: unconfirmed, fail closed); the whole body does.
  func testTheRecordWatchConfirmsOnlyAWholeBody() throws {
    let folder = try TempFolder()
    defer { folder.remove() }
    try folder.write("signals.jsonl", "")
    let injection = try PromptInjection.make(line: try preface(), body: try body()).get()
    let line = try preface().text
    let body = try body().text
    let stall = body.index(body.startIndex, offsetBy: 1_425)
    let records = [
      String(body.dropFirst(2_040)),
      String(body[..<stall]) + String(body[body.index(stall, offsetBy: 1_022)...]),
      body + "[201~",
    ].map { runTogether(line, $0) } + [wrapped(line, body)]
    for (index, record) in records.enumerated() {
      let stdin = try JSONSerialization.data(withJSONObject: [
        "hook_event_name": "UserPromptSubmit", "session_id": "s1", "transcript_path": folder.path("t.jsonl"),
        "prompt_id": "p\(index)", "prompt": record,
      ])
      let spooled = ClaudeHookProjection.line(
        stdin: stdin, event: "UserPromptSubmit", agent: testAgent, generation: 1, at: Clock.at(10 + Double(index)))
      try folder.append("signals.jsonl", String(decoding: spooled, as: UTF8.self))
    }
    let id = UUID()
    let signals = AgentPaneSignals(
      .init(
        agent: testAgent, generation: 1, subscription: .claudePersonal, spoolPath: folder.path("signals.jsonl"),
        launchedAt: Clock.at(0), launchVersion: "2.1.295", expectsStatusLine: true)
    ).watchingRecord(id, markers: injection.recordMarkers, since: Clock.at(9)).draining(now: Clock.at(20)).signals
    XCTAssertEqual(signals.recordedAt(id), Clock.at(13), "only the whole body (the 4th record) confirms the write")
  }
}
