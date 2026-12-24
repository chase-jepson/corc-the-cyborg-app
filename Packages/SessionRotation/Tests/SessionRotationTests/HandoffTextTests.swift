import AgentSignalsCore
import Foundation
import XCTest
@testable import SessionRotation

/// S3 #5–#6 — the request, Continue and kickoff texts; reading the handoff and the readiness line.
final class HandoffTextTests: XCTestCase {
  private let nonce = "0123456789ABCDEF"

  // MARK: One-line writes (I26)

  func testHandoffRequestIsOneLineUnder800WithTheNonceAndAStatusLine() {
    let request = RotationTemplates.handoffRequest(nonce: nonce)
    XCTAssertLessThanOrEqual(request.count, RotationTemplates.lineLimit)
    XCTAssertFalse(request.contains("\n"))
    XCTAssertFalse(request.contains("\r"))
    XCTAssertTrue(request.hasPrefix("Corc"))
    XCTAssertTrue(request.contains(RotationTemplates.handoffBegin(nonce)))
    XCTAssertTrue(request.contains(RotationTemplates.handoffEnd(nonce)))
    // ⟲ Chase's ruling, 2026-11-04: all four words, each with its meaning. An undefined word decided whether work started.
    XCTAssertTrue(request.contains("STATUS: working (you can carry on alone)"))
    XCTAssertTrue(request.contains("STATUS: waiting (you were told to wait or need the user's OK or answer)"))
    XCTAssertTrue(request.contains("STATUS: blocked (something outside stops you)"))
    XCTAssertTrue(request.contains("STATUS: done (nothing is left)"))
    XCTAssertTrue(request.contains("final message"))
    // The tests that read its echo in a capped box drive this text: the request has no words of its own here.
    XCTAssertEqual(request, RotationRequest.text(nonce: nonce))
    XCTAssertFalse(request.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F })
  }

  /// ⟲ MUST-2: the hook helper keeps the whole of a reply that holds one of the rotation's lines, so the lines
  /// asked for here must be markers it knows, in either spelling of the nonce — and their words stay the ones
  /// every agent was asked for.
  func testTheRotationsLinesAreTheMarkersTheHelperKeepsAReplyFor() {
    for nonce in [nonce, RotationEnvironment.randomNonce(), RotationEnvironment.randomNonce().lowercased()] {
      for line in [RotationTemplates.handoffBegin(nonce), RotationTemplates.handoffEnd(nonce), RotationTemplates.readyLine(nonce)] {
        XCTAssertTrue(ReplyCapture.holdsRotationMarker("Here it is:\n" + line + "\n"), line)
      }
    }
    XCTAssertEqual(RotationTemplates.handoffBegin("0A1B2C3D"), "CORC-HANDOFF-BEGIN 0A1B2C3D")
    XCTAssertEqual(RotationTemplates.handoffEnd("0A1B2C3D"), "CORC-HANDOFF-END 0A1B2C3D")
    XCTAssertEqual(RotationTemplates.readyLine("0A1B2C3D"), "CORC-READY 0A1B2C3D")
  }

  func testContinueCarriesItsNonce() {
    let line = RotationTemplates.continueLine(nonce: nonce)
    XCTAssertEqual(line, "Corc rotation \(nonce): Continue with the next step from the handoff.")
  }

  // MARK: S1's PromptLine rules, pinned here (S1 owns the validator)

  /// Starts with "CommandOS"; carries `nonce` (hex, 8–64); one line of at most 800 UTF-16 units; no
  /// control characters; no word starting with / ! # ? @.
  private func assertPromptLine(_ text: String, nonce: String, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertTrue(text.hasPrefix("Corc"), "starts with Corc", file: file, line: line)
    XCTAssertNotNil(nonce.range(of: "^[0-9A-Fa-f]{8,64}$", options: .regularExpression), "hex nonce", file: file, line: line)
    let tokens = text.split(whereSeparator: { $0.isWhitespace || $0 == ":" }).map(String.init)
    XCTAssertTrue(tokens.contains(nonce), "carries the nonce as a word", file: file, line: line)
    XCTAssertLessThanOrEqual(text.utf16.count, RotationTemplates.lineLimit, file: file, line: line)
    XCTAssertFalse(
      text.unicodeScalars.contains { $0.value < 0x20 || (0x7F...0x9F).contains($0.value) || $0 == "\u{2028}" || $0 == "\u{2029}" },
      "one line, no control characters", file: file, line: line)
    let words = text.split(whereSeparator: { $0.isWhitespace })
    XCTAssertFalse(words.contains { "/!#?@".contains($0.first ?? " ") }, "no word starts with / ! # ? @", file: file, line: line)
  }

  func testHandoffRequestAndContinueMeetThePromptLineRules() {
    let longest = String(repeating: "F", count: 64)
    for nonce in [nonce, "ABCDEF01", longest, RotationEnvironment.randomNonce()] {
      assertPromptLine(RotationTemplates.handoffRequest(nonce: nonce), nonce: nonce)
      assertPromptLine(RotationTemplates.continueLine(nonce: nonce), nonce: nonce)
    }
  }

  func testTheLiveNonceIsSixteenHexCharacters() {
    XCTAssertNotNil(RotationEnvironment.randomNonce().range(of: "^[0-9A-F]{16}$", options: .regularExpression))
    XCTAssertNotEqual(RotationEnvironment.randomNonce(), RotationEnvironment.randomNonce())
  }

  // MARK: Kickoff (A7)

  func testKickoffCarriesTheReadinessNonceTheHandoffAndUnconfirmedMessages() {
    let message = UnconfirmedMessage(id: "7F3A91C2", sender: "claude·personal·opus 2", firstLine: "Please rebase.")
    let kickoff = RotationTemplates.kickoff(
      handoff: "Goal: ship.\nSTATUS: working", readinessNonce: nonce, unconfirmed: [message], handoffFile: nil)
    XCTAssertTrue(kickoff.contains("reply with exactly \(RotationTemplates.readyLine(nonce)) and nothing else."))
    XCTAssertTrue(kickoff.contains("Goal: ship."))
    XCTAssertTrue(kickoff.contains("- 7F3A91C2 from claude·personal·opus 2"))
    XCTAssertFalse(kickoff.contains("Please rebase."), "another agent's words never reach the argv kickoff")
    XCTAssertTrue(kickoff.contains("read_messages"))
    XCTAssertLessThanOrEqual(kickoff.utf8.count, RotationTemplates.kickoffLimitBytes)
  }

  /// Messages are named by id and sender only (corc4's ruling), so their lines can no longer push a
  /// kickoff with a handoff under its 24 KB cap past 32 KB: it stays inline, and no first line shows.
  func testMessageLinesNeverPushAKickoffPast32KB() {
    let file = URL(fileURLWithPath: "/private/tmp/data/agents/a/handoffs/1-20261007-120000-000.md")
    let handoff = String(repeating: "x", count: 24 * 1024)
    let messages = (1...20).map {
      UnconfirmedMessage(id: String(format: "%08X", $0), sender: "codex·personal·sol 1", firstLine: String(repeating: "🚀", count: 300))
    }
    let kickoff = RotationTemplates.kickoff(handoff: handoff, readinessNonce: nonce, unconfirmed: messages, handoffFile: file)
    XCTAssertLessThanOrEqual(kickoff.utf8.count, RotationTemplates.kickoffLimitBytes)
    XCTAssertTrue(kickoff.contains(handoff))
    XCTAssertFalse(kickoff.contains(file.path))
    XCTAssertFalse(kickoff.contains("🚀"))
    XCTAssertTrue(kickoff.contains("00000014"))  // the message list stays
    XCTAssertTrue(kickoff.contains(RotationTemplates.readyLine(nonce)))
  }

  func testTheKickoffCarriesNoNULByte() {
    let message = UnconfirmedMessage(id: "7F3A91C2", sender: "codex", firstLine: "a\u{0}b")
    let kickoff = RotationTemplates.kickoff(handoff: "Goal\u{0}: ship", readinessNonce: nonce, unconfirmed: [message], handoffFile: nil)
    XCTAssertFalse(kickoff.unicodeScalars.contains("\u{0}"))
    XCTAssertTrue(kickoff.contains("Goal: ship"))
  }

  func testAHandoffOver24KBIsNotInlinedButNamedByItsFile() {
    let file = URL(fileURLWithPath: "/private/tmp/data/agents/a/handoffs/1-20261007-120000-000.md")
    let over = String(repeating: "y", count: 25 * 1024)
    let named = RotationTemplates.kickoff(handoff: over, readinessNonce: nonce, unconfirmed: [], handoffFile: file)
    XCTAssertTrue(named.contains(file.path))
    XCTAssertFalse(named.contains(over))
    let under = String(repeating: "y", count: 23 * 1024)
    let inline = RotationTemplates.kickoff(handoff: under, readinessNonce: nonce, unconfirmed: [], handoffFile: file)
    XCTAssertTrue(inline.contains(under))
  }

  // MARK: Capture (S3 #5)

  func testHandoffIsTheTextBetweenThisNoncesMarkers() {
    let reply = """
      Done. Here is the handoff.
      ```
      CORC-HANDOFF-BEGIN \(nonce)
      Goal: finish the parser.
      Next: run the tests.
      STATUS: working
      CORC-HANDOFF-END \(nonce)
      ```
      """
    let captured = HandoffCapture.extract(from: reply, nonce: nonce)
    XCTAssertEqual(captured, CapturedHandoff(text: "Goal: finish the parser.\nNext: run the tests.\nSTATUS: working", status: .working))
  }

  func testAMissingOrForeignNonceIsNotReceived() {
    XCTAssertNil(HandoffCapture.extract(from: "Goal: x\nSTATUS: working", nonce: nonce))
    let foreign = "CORC-HANDOFF-BEGIN FFFF0000FFFF0000\nGoal\nCORC-HANDOFF-END FFFF0000FFFF0000"
    XCTAssertNil(HandoffCapture.extract(from: foreign, nonce: nonce))
    let mixed = "CORC-HANDOFF-BEGIN \(nonce)\nGoal\nCORC-HANDOFF-END FFFF0000FFFF0000"
    XCTAssertNil(HandoffCapture.extract(from: mixed, nonce: nonce))
    XCTAssertNil(HandoffCapture.extract(from: "CORC-HANDOFF-BEGIN \(nonce)\n\nCORC-HANDOFF-END \(nonce)", nonce: nonce))
  }

  func testStatusLineValues() {
    XCTAssertEqual(HandoffCapture.status(of: "a\nSTATUS: working"), .working)
    XCTAssertEqual(HandoffCapture.status(of: "a\n**STATUS: done**"), .done)
    XCTAssertEqual(HandoffCapture.status(of: "status: Blocked on review"), .blocked)
    XCTAssertEqual(HandoffCapture.status(of: "STATUS: maybe"), .unknown)
    XCTAssertEqual(HandoffCapture.status(of: "no status here"), .unknown)
  }

  // MARK: Readiness (S3 #6)

  func testReadinessNeedsThisNonceOnALineOfItsOwn() {
    XCTAssertTrue(HandoffCapture.confirmsReadiness("Read it.\nCORC-READY \(nonce)", nonce: nonce))
    XCTAssertTrue(HandoffCapture.confirmsReadiness("`CORC-READY \(nonce)`", nonce: nonce))
    XCTAssertFalse(HandoffCapture.confirmsReadiness("CORC-READY FFFF0000FFFF0000", nonce: nonce))
    XCTAssertFalse(HandoffCapture.confirmsReadiness("CORC-READY \(nonce)X", nonce: nonce))
    XCTAssertFalse(HandoffCapture.confirmsReadiness("I read the handoff.", nonce: nonce))
  }
}
