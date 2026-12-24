import AgentStateCore
import Foundation
import XCTest
@testable import SessionMessaging

/// lane-paste R3: a held-back Enter keeps its reason — a code and the injector's sentence — in the
/// ledger's `uncertain` event and on the message, so a tester and the owner's row can show why.
final class WithheldEnterTests: XCTestCase {
  private let sentence = "The pasted message body did not show on this session's screen."

  /// The delivery step of a message whose Enter the injector held back with `detail` and `code`.
  private func withheld(_ detail: String, code: String) async throws -> (ledger: MessageLedger, id: UUID) {
    let team = Team()
    let ledger = try await memoryLedger(team)
    let board = StatusBoard()
    await board.set(ready(team.bob))
    let message = try await send(ledger, from: team.alice, to: team.bob.name, book: team.book)
    let outcome = try await driver(ledger, FakeInjector([.success(.enterWithheld(detail, code: code))]), board)
      .step(team.bob.agentID)
    guard case .enterWithheld(_, detail) = outcome else {
      XCTFail("\(outcome)")
      return (ledger, message.id)
    }
    return (ledger, message.id)
  }

  /// ⟲ The message says why, and the chip's own words stay.
  func testAWithheldEnterKeepsItsCodeAndSentence() async throws {
    let (ledger, id) = try await withheld(sentence, code: "screenBodyMissing")
    let message = await ledger.state(of: id)
    XCTAssertEqual(message?.state, .uncertain)
    XCTAssertEqual(message?.uncertainReason, .enterWithheld)
    XCTAssertEqual(message?.withheldEnter, WithheldEnter(code: "screenBodyMissing", detail: sentence))
    XCTAssertEqual(message?.reason, "Corc pasted it but didn't press Enter")
  }

  /// ⟲ The event's file form: `code` and `detail` beside the reason.
  func testTheEventCarriesTheCodeAndTheSentence() throws {
    let id = try XCTUnwrap(UUID(uuidString: "00000000-0000-4000-8000-00000000000a"))
    let event = LedgerEvent(
      at: Date(timeIntervalSince1970: 1_791_776_208.847),
      change: .uncertain(id, .enterWithheld, why: WithheldEnter(code: "screenBodyMissing", detail: sentence)))
    let payload = try event.encoded()
    XCTAssertEqual(
      String(decoding: payload, as: UTF8.self),
      #"{"at":1791776208847,"code":"screenBodyMissing","detail":"The pasted message body did not show on this session's screen.","#
        + #""id":"00000000-0000-4000-8000-00000000000A","kind":"uncertain","reason":"enterWithheld","v":1}"#)
    XCTAssertEqual(try LedgerEvent.decode(payload, revision: 1), event)
  }

  /// ⟲ An event written before the code existed (every ledger of the 2026-10-11 pass) still reads, with no
  /// reason; and every other not-confirmed event is written as before.
  func testAnEventFromBeforeTheCodeStillReads() throws {
    let id = try XCTUnwrap(UUID(uuidString: "00000000-0000-4000-8000-00000000000a"))
    let old = Data(
      #"{"at":1791776208847,"id":"00000000-0000-4000-8000-00000000000A","kind":"uncertain","reason":"enterWithheld","v":1}"#.utf8)
    let event = try LedgerEvent.decode(old, revision: 1)
    XCTAssertEqual(event.change, .uncertain(id, .enterWithheld))
    XCTAssertEqual(try event.encoded(), old)
    XCTAssertEqual(
      String(decoding: try LedgerEvent(at: event.at, change: .uncertain(id, .notRecorded)).encoded(), as: UTF8.self),
      #"{"at":1791776208847,"id":"00000000-0000-4000-8000-00000000000A","kind":"uncertain","reason":"notRecorded","v":1}"#)
  }

  /// ⟲ The reason is the injector's text: it goes in as one bounded line, and the code as letters and digits.
  func testTheReasonIsCleanedOnTheWayIn() async throws {
    let hostile = "line one\nline two\u{1B}[2J\t" + String(repeating: "x", count: 500)
    let (ledger, id) = try await withheld(hostile, code: "screen\nBody Missing!\u{1B}" + String(repeating: "z", count: 80))
    let message = await ledger.state(of: id)
    let why = try XCTUnwrap(message?.withheldEnter)
    XCTAssertFalse(why.detail.contains("\n"))
    XCTAssertFalse(why.detail.unicodeScalars.contains { $0.value < 0x20 })
    XCTAssertTrue(why.detail.hasPrefix("line one line two"))
    XCTAssertEqual(why.detail.count, MessageLedger.detailCharacters)
    XCTAssertEqual(why.code, String(("screenBodyMissing" + String(repeating: "z", count: 80)).prefix(WithheldEnter.codeCharacters)))
    // The same cleaning on the way back from a journal someone edited.
    let edited = Data(
      #"{"at":1,"code":"a b\n<c>","detail":"one\ntwo","id":"00000000-0000-4000-8000-00000000000A","kind":"uncertain","reason":"enterWithheld","v":1}"#.utf8)
    guard case .uncertain(_, _, let read) = try LedgerEvent.decode(edited, revision: 1).change else { return XCTFail("not uncertain") }
    XCTAssertEqual(read, WithheldEnter(code: "abc", detail: "one two"))
  }

  /// ⟲ The reason belongs to the held-back Enter: another not-confirmed reason never carries one, whatever
  /// its event says.
  func testAReasonOnAnotherNotConfirmedEventIsDropped() async throws {
    let (ledger, id) = try await withheld(sentence, code: "screenBodyMissing")
    let stray = WithheldEnter(code: "screenBodyMissing", detail: sentence)
    let lost = try await ledger.snapshot.applying(
      LedgerEvent(at: t0.addingTimeInterval(9), change: .uncertain(id, .bodyLost, why: stray)))
    XCTAssertEqual(lost.message(id)?.uncertainReason, .bodyLost)
    XCTAssertNil(lost.message(id)?.withheldEnter)
  }

  /// ⟲ lane-prec: a held paste the screen rule judged keeps its last look's facts in the event, under
  /// `look` beside the code — numbers, flags and words — and reads back the same. A record like
  /// AgentSignalsCore's `ScreenLookTests` one (the click-inside lookalike), as the journal keeps it.
  func testTheEventCarriesTheScreensLook() throws {
    let id = try XCTUnwrap(UUID(uuidString: "00000000-0000-4000-8000-00000000000a"))
    let look = WithheldLook(
      numbers: [
        "cursorRow": 31, "cursorColumn": 10, "screenRows": 40, "looks": 62, "msSinceWrite": 3420, "topRuleRow": 30,
        "bottomRuleRow": 37, "boxRows": 6, "caretRowLength": 40, "viewBytesSinceWrite": 600, "msSinceViewFed": 3410,
        "yDisp": 0, "yBase": 0, "seenCaretInsideText": 62, "msToLineOnScreen": 420,
      ],
      flags: ["isRedrawing": false, "boxIsLine": false, "boxHasLine": true, "screenHasLine": true],
      words: ["part": "whole", "reading": "notShown", "unseen": "caretInsideText", "before": "empty"])
    let line = "The pasted line did not show on this session's screen."
    let event = LedgerEvent(
      at: Date(timeIntervalSince1970: 1_791_776_208.847),
      change: .uncertain(id, .enterWithheld, why: WithheldEnter(code: "screenLineMissing", detail: line, look: look)))
    let payload = try event.encoded()
    XCTAssertEqual(
      String(decoding: payload, as: UTF8.self),
      #"{"at":1791776208847,"code":"screenLineMissing","detail":"The pasted line did not show on this session's screen.","#
        + #""id":"00000000-0000-4000-8000-00000000000A","kind":"uncertain","#
        + #""look":{"flags":{"boxHasLine":true,"boxIsLine":false,"isRedrawing":false,"screenHasLine":true},"#
        + #""numbers":{"bottomRuleRow":37,"boxRows":6,"caretRowLength":40,"cursorColumn":10,"cursorRow":31,"looks":62,"#
        + #""msSinceViewFed":3410,"msSinceWrite":3420,"msToLineOnScreen":420,"screenRows":40,"seenCaretInsideText":62,"#
        + #""topRuleRow":30,"viewBytesSinceWrite":600,"yBase":0,"yDisp":0},"#
        + #""words":{"before":"empty","part":"whole","reading":"notShown","unseen":"caretInsideText"}},"#
        + #""reason":"enterWithheld","v":1}"#)
    XCTAssertEqual(try LedgerEvent.decode(payload, revision: 1), event)
  }

  /// ⟲ The look is facts only: every name and word goes in — and comes back from a journal someone edited —
  /// as letters and digits, at most `WithheldLook.maxEntries` of each kind.
  func testTheLookIsCleanedOnTheWayInAndBack() throws {
    let many = Dictionary(uniqueKeysWithValues: (0..<100).map { ("n\($0)", $0) })
    let look = WithheldLook(
      numbers: many, flags: ["is\nRedrawing": true], words: ["un seen": "caret <Not> at\u{1B}[2J end", "": "dropped"])
    XCTAssertEqual(look.numbers.count, WithheldLook.maxEntries)
    XCTAssertEqual(look.flags, ["isRedrawing": true])
    XCTAssertEqual(look.words, ["unseen": "caretNotat2Jend"])
    let edited = Data(
      (#"{"at":1,"code":"screenLineMissing","detail":"x","id":"00000000-0000-4000-8000-00000000000A","kind":"uncertain","#
        + #""look":{"words":{"a b":"<script>alert(1)</script>"},"numbers":{"c\nd":7}},"reason":"enterWithheld","v":1}"#).utf8)
    guard case .uncertain(_, _, let read) = try LedgerEvent.decode(edited, revision: 1).change else { return XCTFail("not uncertain") }
    XCTAssertEqual(read?.look, WithheldLook(numbers: ["cd": 7], flags: [:], words: ["ab": "scriptalert1script"]))
  }

  /// ⟲ Review LOW-1: a look that does not read — a wrong type anywhere in it — is dropped, never the event:
  /// the held Enter's code and sentence still read, and so does the ledger.
  func testALookThatDoesNotReadIsDroppedNotTheEvent() throws {
    let start = #"{"at":1,"code":"screenLineMissing","detail":"x","id":"00000000-0000-4000-8000-00000000000A","kind":"uncertain","#
    for look in [#""look":5,"#, #""look":{"numbers":{"a":"x"}},"#, #""look":{"flags":[true]},"#, #""look":null,"#] {
      let event = try LedgerEvent.decode(Data((start + look + #""reason":"enterWithheld","v":1}"#).utf8), revision: 1)
      guard case .uncertain(_, .enterWithheld, let why) = event.change else { return XCTFail(look) }
      XCTAssertEqual(why, WithheldEnter(code: "screenLineMissing", detail: "x"), look)
    }
  }

  /// ⟲ The reason belongs to the held-back Enter: it goes when the message is typed again.
  func testTheReasonGoesWhenTheMessageWaitsAgain() async throws {
    let (ledger, id) = try await withheld(sentence, code: "screenBodyMissing")
    _ = try await ledger.retry(id, search: FakeSearch(), now: t0.addingTimeInterval(60))
    let requeued = await ledger.state(of: id)
    XCTAssertEqual(requeued?.state, .queued)
    XCTAssertNil(requeued?.uncertainReason)
    XCTAssertNil(requeued?.withheldEnter)
  }
}
