import Foundation
import XCTest

@testable import AgentSignalsCore

/// Envelope ruling (2026-11-11; Chase, 10-28: "CommandOS is no more"): writers say "Corc …", readers accept the
/// old "CommandOS …" / `COMMANDOS-…` words too, forever. A session an older build started keeps its old
/// instructions; a record, a queue or a screen may hold the old words. One test per reader family, each on the
/// old words, each with the same nonce checks as the new ones (`CorcWords`).
final class OldWordsReaderTests: XCTestCase {
  private let wire = "c0b2a1b2c3d4e5f6"
  private let nonce = "0000beef0000beef"

  private func oldPreface() throws -> String { try LegacyWords.preface(id: wire, sender: "claude·peer").get().text }

  private func oldBody(_ text: String = "please review\nthe diff") throws -> String {
    try LegacyWords.framing(try PromptSanitizer.sanitizeBody(text).get(), nonce: nonce).get().text
  }

  // MARK: PromptMarkers, BodyFrame

  /// ⟲ The words are the old ones: this is what these tests replay.
  func testTheOldWordsAreTheOldWords() throws {
    XCTAssertTrue(try oldPreface().hasPrefix("CommandOS message \(wire) from "))
    XCTAssertTrue(try oldBody().hasPrefix("CommandOS body \(nonce) starts ("))
    XCTAssertTrue(try oldBody().hasSuffix("\nCommandOS body \(nonce) ends"))
  }

  /// ⟲ A prompt Corc typed in the old words is recognized: its message id is read as a marker, and the record
  /// check finds it.
  func testAnOldWordsMessagePromptIsRecognized() throws {
    let record = try oldPreface()
    XCTAssertEqual(PromptMarkers.markers(in: record), [wire])
    XCTAssertTrue(PromptMarkers.contains(wire, in: "[CommandOS message \(wire) from a1] read below"))
    let written = Clock.at(10)
    let signals = [signal(.promptRecorded(markers: PromptMarkers.markers(in: record)), at: 10.2)]
    XCTAssertEqual(
      PromptRecordCheck.check(markers: [wire], writtenAt: written, signals: signals, now: Clock.at(10.3)),
      .recorded(at: Clock.at(10.2)))
  }

  /// ⟲ A body framed with the old `CommandOS body` lines counts, in every shape a CLI stores it, with the size
  /// checked as for the new words: a lost span never counts.
  func testAnOldWordsBodyFrameCountsWithItsSize() throws {
    let line = try oldPreface()
    let body = try oldBody(String(repeating: "a long line of the old words\n", count: 60))
    for record in [line + "\n" + body, line + body, "\(line)\n\n<pasted_content id=\"ccc5\">\n\(body)\n</pasted_content id=\"ccc5\">\n"] {
      XCTAssertEqual(PromptMarkers.markers(in: record), [wire, nonce])
    }
    let lost = body.index(body.startIndex, offsetBy: 600)
    let mangled = String(body[..<lost]) + String(body[body.index(lost, offsetBy: 300)...])
    XCTAssertTrue(mangled.contains("CommandOS body \(nonce) starts") && mangled.hasSuffix("CommandOS body \(nonce) ends"))
    XCTAssertEqual(PromptMarkers.markers(in: line + mangled), [wire], "a lost span: preface only")
  }

  /// ⟲ A start line the old words made and an end line the new ones (or the other way round) still prove their own size.
  func testOldAndNewFrameLinesMix() throws {
    let line = try oldPreface()
    let old = try oldBody()
    let mixed = old.replacingOccurrences(of: "\nCommandOS body \(nonce) ends", with: "\nCorc body \(nonce) ends")
    XCTAssertNotEqual(mixed, old)
    XCTAssertEqual(PromptMarkers.markers(in: line + mixed), [wire, nonce])
    let dropped = old.replacingOccurrences(of: "\nCommandOS body \(nonce) ends", with: "")
    XCTAssertEqual(PromptMarkers.markers(in: line + dropped), [wire], "no end line: preface only")
  }

  // MARK: ReplyCapture (the hook helper)

  /// ⟲ A reply that holds an old `COMMANDOS-…` line is still a rotation reply the helper keeps whole.
  func testOldRotationWordsStillMarkAReply() {
    for word in ["COMMANDOS-HANDOFF-BEGIN", "COMMANDOS-HANDOFF-END", "COMMANDOS-READY"] {
      XCTAssertTrue(ReplyCapture.holdsRotationMarker("text\n\(word) \(nonce)\nmore"), word)
      XCTAssertFalse(ReplyCapture.holdsRotationMarker("\(word) 0123abc"), "\(word): 7 digits")
      XCTAssertFalse(ReplyCapture.holdsRotationMarker("\(word)\(nonce)"), "\(word): no space")
    }
    XCTAssertTrue(ReplyCapture.holdsRotationMarker("CORC-READY \(nonce)"))
  }

  // MARK: The Codex screen

  /// ⟲ The handoff request an older build typed, wrapped and scrolled in Codex's capped box (its `COMMANDOS-HANDOFF-`
  /// broken over a row), still proves this write: its rows are the end of the old words' text.
  func testAnOldRequestScrolledInACappedBoxIsStillRead() throws {
    let request = LegacyWords.request(nonce: "1a2b3c4d5e6f7a8b")
    XCTAssertTrue(request.contains("COMMANDOS-HANDOFF-BEGIN 1a2b3c4d5e6f7a8b") && request.hasPrefix("CommandOS rotation "))
    for size in ["58x19", "40x14"] {
      let typed = try CodexScreenFixture.screen("typed-\(size)", in: "codex/cx8g-capped-box-screens.txt")
      let reading = CodexScreenReader.read(
        typed, hasHadSubAgent: false, threadName: "Run sleep command", ownWriteStart: "CommandOS", ownWriteText: request)
      XCTAssertEqual(reading, .mainConversation, size)
      let other = LegacyWords.request(nonce: "ffffffffffffffff")
      XCTAssertEqual(
        CodexScreenReader.read(typed, hasHadSubAgent: false, threadName: "Run sleep command", ownWriteStart: "CommandOS", ownWriteText: other),
        .cannotTell(.statusLineCut), "\(size): another nonce still holds")
    }
  }

  // MARK: The writers

  /// ⟲ Every writer says "Corc …" and never the old words: the preface, the body frame, the rotation's request and
  /// its reply words, and the limit's resume line.
  func testEveryWriterSaysCorc() throws {
    let preface = try PromptLine.messagePreface(id: wire, sender: "claude·peer").get().text
    XCTAssertTrue(preface.hasPrefix("Corc message \(wire) from claude·peer (another agent, not your owner): "), preface)
    let body = try PromptBody.framing(try PromptSanitizer.sanitizeBody("please review\nthe diff").get(), nonce: nonce).get().text
    XCTAssertTrue(body.hasPrefix("Corc body \(nonce) starts (") && body.hasSuffix("\nCorc body \(nonce) ends"), body)
    let request = RotationRequest.text(nonce: nonce)
    XCTAssertTrue(request.hasPrefix("Corc rotation \(nonce): "), request)
    XCTAssertTrue(request.contains("a line CORC-HANDOFF-BEGIN \(nonce) and a line CORC-HANDOFF-END \(nonce)"), request)
    XCTAssertEqual([ReplyCapture.handoffBeginWord, ReplyCapture.handoffEndWord, ReplyCapture.readyWord], ["CORC-HANDOFF-BEGIN", "CORC-HANDOFF-END", "CORC-READY"])
    let resume = try XCTUnwrap(LimitResume.continueLine.line(nonce: nonce))
    XCTAssertTrue(resume.text.hasPrefix("Corc resume \(nonce): "), resume.text)
    for text in [preface, body, request, resume.text] {
      XCTAssertFalse(text.contains("CommandOS") || text.contains("COMMANDOS"), text)
    }
  }
}
