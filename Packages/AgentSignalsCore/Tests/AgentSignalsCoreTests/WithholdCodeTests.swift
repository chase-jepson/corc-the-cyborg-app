import Foundation
import XCTest
@testable import AgentSignalsCore

/// lane-paste R3: every sentence a held-back write can carry has a code for the caller's record.
final class WithholdCodeTests: XCTestCase {
  /// ⟲ Each sentence the guards and the runner give, word for word, and its code.
  func testEverySentenceHasItsCode() {
    let sentences: [(String, WithholdCode)] = [
      ("The pasted line did not show on this session's screen.", .screenLineMissing),
      ("The message is in this session's input box, but the cursor is not at its end. Corc did not press Enter.", .screenLineMissing),
      ("The pasted message body did not show on this session's screen.", .screenBodyMissing),
      ("This session's input box holds more than Corc pasted.", .screenNotOnlyOurs),
      ("This session's input box does not show all that Corc pasted.", .screenNotWhole),
      ("Corc couldn't see all it pasted: this session's pane is under 58 columns or under 24 rows.", .screenNotWhole),
      ("This session's input box is not at its plain prompt.", .screenOtherMode),
      ("Corc can't read this session's screen: Claude is not on its full screen.", .screenNotAlternate),
      ("This session's input box was not empty when Corc pasted.", .screenNotEmptyBefore),
      ("Corc could not see this session's input box before it pasted.", .screenNotSeenBefore),
      ("The pasted line did not show in the session.", .outputLineMissing),
      ("The pasted message body did not show in the session.", .outputBodyMissing),
      ("Corc could not see what the session showed after the paste.", .cannotSee),
      ("The session changed after the paste (a permission prompt).", .sessionChanged),
      ("You typed in this session while Corc was pasting.", .ownerTyped),
      ("Corc couldn't write the pasted message into the session (timed out).", .writeFailed),
      ("The write was stopped before it finished.", .stopped),
      ("The session did not record Corc's input within 5 seconds.", .notRecorded),
      ("A permission prompt shows in this session.", .held),
      ("", .held),
    ]
    for (sentence, code) in sentences { XCTAssertEqual(WithholdCode.of(sentence), code, sentence) }
    XCTAssertEqual(Set(sentences.map(\.1)), Set(WithholdCode.allCases))
  }

  /// ⟲ lane-prec review LOW-2: the screen rule's codes — the ones whose held write carries a `ScreenLook` —
  /// are exactly the `screen…` codes.
  func testTheScreenRulesCodesAreTheScreenCodes() {
    let screen = WithholdCode.allCases.filter(\.isScreenRule)
    XCTAssertEqual(Set(screen), Set(WithholdCode.allCases.filter { $0.rawValue.hasPrefix("screen") }))
    XCTAssertEqual(screen.count, 8)
  }

  /// ⟲ The guards' own outcomes carry those sentences: a decision's reason never falls to `held` by a
  /// change of wording.
  func testTheGuardsReasonsMapToTheirCodes() throws {
    XCTAssertEqual(WithholdCode.of(PasteChecks.cannotSee), .cannotSee)
    XCTAssertEqual(WithholdCode.of(PaneInjectionRunner.unconfirmed), .notRecorded)
    XCTAssertEqual(WithholdCode.of(PaneInjectionRunner.typedBeforeTheEnter), .ownerTyped)
    XCTAssertEqual(WithholdCode.of(PaneInjectionRunner.cancelled), .stopped)
    XCTAssertEqual(WithholdCode.of(WithholdReason.sessionChanged("a turn ended")), .sessionChanged)
    XCTAssertEqual(WithholdCode.of(WithholdReason.writeFailed("the Enter", PaneWriteTimedOut(written: 0))), .writeFailed)
    let write = try ClaudePasteEchoFixture.write()
    let terminal = try ClaudePasteEchoFixture.terminal("w58x40", through: "whole")
    let decision = EnterGuard.decide(
      machine: .claudeAtPrompt(), kind: .message, injection: write.injection, pasteStartedAt: Clock.at(10),
      pasteMark: terminal.before.mark, now: Clock.at(10.5), context: openContext(terminal: terminal.after))
    guard case .withhold(let reason) = decision else { return XCTFail("\(decision)") }
    XCTAssertEqual(WithholdCode.of(reason), .outputBodyMissing)
    let onScreen = EnterGuard.decide(
      machine: .claudeAtPrompt(), kind: .message, injection: write.injection, pasteStartedAt: Clock.at(10),
      pasteMark: terminal.before.mark, now: Clock.at(10.5), context: openContext(terminal: terminal.after),
      screen: try ClaudePasteEchoFixture.screen("w58x40-line"), boxBefore: .empty)
    guard case .withhold(let screenReason) = onScreen else { return XCTFail("\(onScreen)") }
    XCTAssertEqual(WithholdCode.of(screenReason), .screenBodyMissing)
  }
}
