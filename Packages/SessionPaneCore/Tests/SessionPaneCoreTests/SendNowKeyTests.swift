import Foundation
import XCTest

@testable import SessionPaneCore

/// lane-sendnow (backlog-delta K12): Claude's send-now chord — Ctrl-Return, or Ctrl-X then Ctrl-S (`chat:sendNow` in
/// Claude 2.1.310's default bindings) — is read as its own kind, so a prompt sent with it can end the owner's draft as
/// Return does. Only that chord, in a form Claude reads: Claude's reader takes `ESC [ code(:shifted(:base))
/// (;modifiers) u` with no event type and no text field, reads the modifiers as Shift 1, Meta 2, Ctrl 4, Super 8 and
/// drops the lock bits, and matches a binding's modifiers exactly. Every newline key (Shift-, Option-Return, Ctrl-J)
/// and every other modified Return stays a key: when unsure, the draft holds. Ctrl-X itself is a chord prefix: a key
/// that types nothing (review-sendnow MUST-2). Byte shapes are SwiftTerm 1.18.0's after Claude pushes kitty flags 5
/// (`SendNowKeysOnARealViewTests` pins them), and their legacy forms.
final class SendNowKeyTests: XCTestCase {
  private func kinds(_ writes: [String]) -> [PaneInputKind] {
    var classifier = PaneInputClassifier()
    return writes.map { classifier.classify(Data($0.utf8)) }
  }

  private static let ctrlX = "\u{1B}[120;5u"
  private static let ctrlS = "\u{1B}[115;5u"
  private static let ctrlReturn = "\u{1B}[13;5u"

  // MARK: Ctrl-Return

  /// ⟲ Ctrl-Return is the send-now chord; its release is no new input (MU11). Pressed with an event type or a text
  /// field, Claude 2.1.310's reader takes no key from it: a key (review-sendnow LOW-3, MX7).
  func testCtrlReturnIsSendNowOnlyInAFormClaudeReads() {
    XCTAssertEqual(kinds([Self.ctrlReturn, "\u{1B}[13;5:3u"]), [.sendNow, .keyRelease])
    XCTAssertEqual(kinds(["\u{1B}[13;5:1u", "\u{1B}[13;5:2u", "\u{1B}[13;5;13u"]), [.key, .key, .key])
  }

  /// ⟲ The newline keys stay keys, never a send (MU1): Shift-Return, Option-Return (kitty Meta, and the legacy
  /// `ESC CR`), Ctrl-J (kitty and the legacy line feed), Shift-Return with Caps Lock on.
  func testTheNewlineKeysStayKeys() {
    let newlines = ["\u{1B}[13;2u", "\u{1B}[13;3u", "\u{1B}\r", "\u{1B}[106;5u", "\n", "\u{1B}[13;66u", "\u{1B}[13;2:1u"]
    let found = kinds(newlines)
    XCTAssertEqual(found, Array(repeating: .key, count: newlines.count), "\(zip(newlines, found).filter { $0.1 != .key })")
  }

  /// ⟲ Any other modified Return stays a key (MU2): Ctrl-Shift, Ctrl-Option, Super, Ctrl-Super, and the kitty Hyper
  /// and Meta bits Claude would drop but SwiftTerm never sends — a chord CommandOS can't place holds the draft.
  func testEveryOtherModifiedReturnStaysAKey() {
    let others = ["\u{1B}[13;6u", "\u{1B}[13;7u", "\u{1B}[13;9u", "\u{1B}[13;13u", "\u{1B}[13;21u", "\u{1B}[13;37u"]
    let found = kinds(others)
    XCTAssertEqual(found, Array(repeating: .key, count: others.count), "\(zip(others, found).filter { $0.1 != .key })")
  }

  /// ⟲ (corc's Q1) SwiftTerm reports Caps Lock (64) on every key it encodes, and kitty's Num Lock is 128; Claude drops
  /// both. So Return and Ctrl-Return keep their meaning with a lock on — and the lock never hides Shift (MU10).
  func testTheLockBitsNeitherHideNorMakeASubmit() {
    XCTAssertEqual(
      kinds(["\u{1B}[13;65u", "\u{1B}[13;129u", "\u{1B}[13;193u", "\u{1B}[13;69u", "\u{1B}[13;133u"]),
      [.enter, .enter, .enter, .sendNow, .sendNow])
    XCTAssertEqual(
      kinds(["\u{1B}[13;66u", "\u{1B}[13;67u", "\u{1B}[13;70u", "\u{1B}[13;73u", "\u{1B}[13;65:3u"]),
      [.key, .key, .key, .key, .keyRelease])
  }

  // MARK: Ctrl-X Ctrl-S

  /// ⟲ Ctrl-S right after Ctrl-X is the send-now chord, in kitty and legacy forms, with Caps Lock on, and with
  /// Ctrl-X's release between (a release is no key to Claude). The Ctrl-X itself is a chord prefix.
  func testCtrlXThenCtrlSIsSendNow() {
    XCTAssertEqual(kinds([Self.ctrlX, Self.ctrlS]), [.chordPrefix, .sendNow])
    XCTAssertEqual(kinds(["\u{18}", "\u{13}"]), [.chordPrefix, .sendNow])
    XCTAssertEqual(kinds(["\u{1B}[120;69u", "\u{1B}[115;69u"]), [.chordPrefix, .sendNow])
    XCTAssertEqual(kinds([Self.ctrlX, "\u{1B}[120;5:3u", Self.ctrlS]), [.chordPrefix, .keyRelease, .sendNow])
  }

  /// ⟲ (review-sendnow F4) Both keys of the chord in ONE write, as V1k's probe wrote them: Claude reads both from one
  /// read and sends now, so it is the send-now chord — kitty, legacy, with Caps Lock. Right after a Ctrl-X it is not
  /// (that Ctrl-X ends the chord). Any other pair in one write is no send-now.
  func testTheChordInOneWriteIsSendNow() {
    XCTAssertEqual(
      kinds(["\u{1B}[120;5u\u{1B}[115;5u", "\u{18}\u{13}", "\u{1B}[120;69u\u{1B}[115;69u"]), [.sendNow, .sendNow, .sendNow])
    XCTAssertEqual(kinds([Self.ctrlX, "\u{1B}[120;5u\u{1B}[115;5u"]), [.chordPrefix, .chordPrefix])
    for other in ["\u{1B}[120;5u\u{1B}[101;5u", "\u{1B}[115;5u\u{1B}[120;5u", "\u{13}\u{18}", "\u{1B}[120;5u\u{1B}[115;6u"] {
      XCTAssertNotEqual(kinds([other]), [.sendNow], other.debugDescription)
    }
  }

  /// ⟲ V1k's K12 probe keys, read from the committed fixture (`docs/evidence/v1k-claude-2-1-310/send-now-k12.json`) as
  /// the tap reads them: Return is an Enter, Ctrl-Return and the one-write Ctrl-X Ctrl-S are send-now.
  /// AgentSignalsCore's `SendNowK12FixtureReplayTests` replays each run with these kinds.
  func testTheK12ProbeKeys() throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let data = try Data(contentsOf: root.appendingPathComponent("docs/evidence/v1k-claude-2-1-310/send-now-k12.json"))
    let runs = try XCTUnwrap((try JSONSerialization.jsonObject(with: data) as? [String: Any])?["runs"] as? [String: Any])
    var found: [String: PaneInputKind] = [:]
    for (name, run) in runs {
      let key = try XCTUnwrap(((run as? [String: Any])?["probe"] as? [String: Any])?["key"] as? String, name)
      var classifier = PaneInputClassifier()
      found[name] = classifier.classify(Data(key.utf8))
    }
    XCTAssertEqual(
      found,
      [
        "k12-enter-busy": .enter, "k12-enter-early": .enter, "k12-enter-hooks": .enter, "k12-ctrlenter-busy": .sendNow,
        "k12-ctrlenter-early": .sendNow, "k12-ctrlenter-hooks": .sendNow, "k12-ctrlxs-busy": .sendNow,
      ])
  }

  /// ⟲ Ctrl-S alone is Claude's stash, not a send (MU3): after nothing, after a plain key, and after a pair that
  /// already sent.
  func testCtrlSAloneIsAKey() {
    XCTAssertEqual(kinds([Self.ctrlS]), [.key])
    XCTAssertEqual(kinds(["\u{13}"]), [.key])
    XCTAssertEqual(kinds(["a", Self.ctrlS]), [.textKey, .key])
    XCTAssertEqual(kinds([Self.ctrlX, Self.ctrlS, Self.ctrlS]), [.chordPrefix, .sendNow, .key])
  }

  /// ⟲ (review-sendnow SHOULD-1) Claude matches the chord's modifiers exactly: Ctrl-X then Ctrl-Shift-S, Option-S or
  /// Ctrl-Super-S is no send-now (Claude drops it: it types nothing), nor is Ctrl-Shift-X then Ctrl-S (MX6).
  func testOnlyExactlyCtrlXThenExactlyCtrlSIsTheChord() {
    for other in ["\u{1B}[115;6u", "\u{1B}[115;3u", "\u{1B}[115;13u"] {
      XCTAssertEqual(kinds([Self.ctrlX, other]), [.chordPrefix, .chordPrefix], "Ctrl-X, \(other.debugDescription)")
    }
    XCTAssertEqual(kinds(["\u{1B}[120;6u", Self.ctrlS]), [.key, .key])
  }

  /// ⟲ A key between Ctrl-X and Ctrl-S ends Claude's chord, so the Ctrl-S is a key (MU4): text, Esc, Ctrl-E (Claude's
  /// external editor), a second Ctrl-X (it cancels the chord: Ctrl-X Ctrl-X Ctrl-S is a cancel and a stash), Return,
  /// Ctrl-Return.
  func testAKeyBetweenCtrlXAndCtrlSBreaksThePair() {
    for between in ["a", "\u{1B}", "\u{1B}[101;5u", Self.ctrlX, "\u{18}", "\r", Self.ctrlReturn] {
      XCTAssertEqual(kinds([Self.ctrlX, between, Self.ctrlS]).last, .key, "Ctrl-X, \(between.debugDescription), Ctrl-S")
    }
  }

  /// ⟲ (review-sendnow MUST-1) Claude binds no Ctrl-X Ctrl-Return: the Ctrl-Return ends the chord and Claude drops it,
  /// so nothing is sent and nothing typed — with Caps Lock too. A later Ctrl-Return on its own sends again (MX1).
  func testCtrlReturnRightAfterCtrlXSendsNothing() {
    XCTAssertEqual(kinds([Self.ctrlX, Self.ctrlReturn]), [.chordPrefix, .chordPrefix])
    XCTAssertEqual(kinds([Self.ctrlX, "\u{1B}[13;69u"]), [.chordPrefix, .chordPrefix])
    XCTAssertEqual(kinds(["\u{18}", Self.ctrlReturn, Self.ctrlReturn]), [.chordPrefix, .chordPrefix, .sendNow])
  }

  /// ⟲ (corc, after the fix round) The first key after a Ctrl-X ends Claude's chord, and unless it sends, Claude types
  /// nothing with it: it drops a key that completes no chord, cancels on Esc or a second Ctrl-X, or runs a chord action
  /// (Ctrl-E's editor, Ctrl-K's stop, Ctrl-A, Tab). So each is a chord prefix — a key to the draft, never a text edit or
  /// a typed key to the owner's proof: text, the erase keys, arrows, Esc, Tab, Shift-Tab, Ctrl-letters, the newline
  /// keys, a modified Return (MY1). The chord is then over: the next key reads as itself.
  func testEveryKeyThatEndsTheChordWithoutSendingTypesNothing() {
    let ends = [
      "a", "é", "日本", "\u{7F}", "\u{08}", "\u{15}", "\u{17}", "\u{1B}\u{7F}", "\u{1B}[3~", "\u{1B}", "\u{1B}[27u", "\u{1B}[A",
      "\u{1B}[D", "\t", "\u{1B}[Z", "\u{1B}[101;5u", "\u{1B}[107;5u", "\u{1B}[97;5u", "\u{05}", "\u{1B}[106;5u", "\n",
      "\u{1B}[13;2u", "\u{1B}[13;3u", "\u{1B}\r", "b", "1", "\u{1B}OP",
    ]
    for end in ends {
      XCTAssertEqual(kinds([Self.ctrlX, end, "a"]), [.chordPrefix, .chordPrefix, .textKey], "Ctrl-X, \(end.debugDescription)")
    }
    XCTAssertFalse(PaneInputKind.chordPrefix.isTextEdit)
  }

  /// ⟲ The chord's other ends keep their meaning: Return in any form Claude reads as Return (CR, kitty, Caps Lock) is
  /// queue-submit, an Enter; Ctrl-S sends now; Ctrl-X Ctrl-M (queue-submit too) stays a key — CommandOS reads no Ctrl-M
  /// as an Enter, so the draft holds (fail closed).
  func testTheChordsSendingEndsKeepTheirMeaning() {
    for enter in ["\r", "\u{1B}[13u", "\u{1B}[13;65u"] {
      XCTAssertEqual(kinds([Self.ctrlX, enter]), [.chordPrefix, .enter], enter.debugDescription)
    }
    XCTAssertEqual(kinds([Self.ctrlX, Self.ctrlS]), [.chordPrefix, .sendNow])
    XCTAssertEqual(kinds([Self.ctrlX, "\u{1B}[109;5u"]), [.chordPrefix, .key])
  }

  /// ⟲ A paste goes past Claude's chord resolver (`onPaste`, not a key): Claude types it and its chord waits on, so the
  /// key after it is still dropped. The paste's text reads as a chord prefix — no text edit, no proof: fail closed —
  /// its edges as edges, and the next key ends the chord. A Ctrl-S after a paste is a key (L5, fail closed). A mouse
  /// or focus report leaves the chord waiting too.
  func testAPasteInTheChordIsTypedAndTheChordWaitsOn() {
    XCTAssertEqual(
      kinds([Self.ctrlX, "\u{1B}[200~", "text", "\u{1B}[201~", "a", "b"]),
      [.chordPrefix, .pasteEdge, .chordPrefix, .pasteEdge, .chordPrefix, .textKey])
    XCTAssertEqual(kinds([Self.ctrlX, "\u{1B}[200~text\u{1B}[201~", "a"]), [.chordPrefix, .chordPrefix, .chordPrefix])
    XCTAssertEqual(kinds([Self.ctrlX, "\u{1B}[200~text\u{1B}[201~", Self.ctrlS]), [.chordPrefix, .chordPrefix, .key])
    XCTAssertEqual(kinds([Self.ctrlX, "\u{1B}[<35;40;9M", "a"]), [.chordPrefix, .mouse, .chordPrefix])
    XCTAssertEqual(kinds([Self.ctrlX, "\u{1B}[I", "a"]), [.chordPrefix, .focus, .chordPrefix])
    XCTAssertEqual(kinds(["\u{1B}[200~text\u{1B}[201~"]), [.paste], "with no chord, a paste is a paste")
  }

  /// ⟲ Claude 2.1.310 cancels a chord 3 s after its Ctrl-X; a Ctrl-S after that is its stash. A Ctrl-S sends only within
  /// 1.5 s of the Ctrl-X; later it is a key (fail closed: the draft holds) (MY2), and so is one the wall clock stamps
  /// before the Ctrl-X (a backward step; MY5). Any other key after a late Ctrl-X still reads as typing nothing (fail
  /// closed: Claude may have typed it).
  func testClaudesChordTimeoutBoundsTheSend() {
    let start = Date(timeIntervalSince1970: 1_791_413_000)
    let after = { (seconds: TimeInterval, key: String) -> PaneInputKind in
      var classifier = PaneInputClassifier()
      XCTAssertEqual(classifier.classify(Data(Self.ctrlX.utf8), at: start), .chordPrefix)
      return classifier.classify(Data(key.utf8), at: start.addingTimeInterval(seconds))
    }
    XCTAssertEqual(after(0.05, Self.ctrlS), .sendNow)
    XCTAssertEqual(after(1.4, Self.ctrlS), .sendNow)
    XCTAssertEqual(after(1.6, Self.ctrlS), .key)
    XCTAssertEqual(after(-0.5, Self.ctrlS), .key)
    XCTAssertEqual(after(10, Self.ctrlS), .key)
    XCTAssertEqual(after(10, "a"), .chordPrefix)
    XCTAssertEqual(after(10, "\r"), .enter)
  }

  /// ⟲ (corc's A2) A terminal reply between Ctrl-X and Ctrl-S breaks the pair: fail closed, the Ctrl-S is a key.
  func testATerminalReplyBetweenBreaksThePair() {
    XCTAssertEqual(kinds([Self.ctrlX, "\u{1B}[12;40R", Self.ctrlS]), [.chordPrefix, .terminalReply, .key])
    XCTAssertEqual(
      kinds(["\u{18}", "\u{1B}]11;rgb:0000/0000/0000\u{1B}\\", "\u{13}"]), [.chordPrefix, .terminalReply, .key])
  }

  /// ⟲ (corc's A2) A paste edge between Ctrl-X and Ctrl-S breaks the pair: an empty paste in one write, and a paste as
  /// SwiftTerm sends it, in three writes.
  func testAPasteEdgeBetweenBreaksThePair() {
    XCTAssertEqual(kinds([Self.ctrlX, "\u{1B}[200~\u{1B}[201~", Self.ctrlS]), [.chordPrefix, .pasteEdge, .key])
    XCTAssertEqual(
      kinds([Self.ctrlX, "\u{1B}[200~", "x", "\u{1B}[201~", Self.ctrlS]),
      [.chordPrefix, .pasteEdge, .chordPrefix, .pasteEdge, .key])
  }

  /// ⟲ (corc's A2) A focus report, a mouse report or a paste's text between them breaks the pair too.
  func testFocusMouseAndPasteTextBetweenBreakThePair() {
    for between in ["\u{1B}[I", "\u{1B}[O", "\u{1B}[<0;12;5M", "\u{1B}[<35;40;9M", "\u{1B}[200~x\u{1B}[201~"] {
      XCTAssertEqual(kinds([Self.ctrlX, between, Self.ctrlS]).last, .key, "Ctrl-X, \(between.debugDescription), Ctrl-S")
    }
  }

  /// ⟲ (corc's A2) Ctrl-X then Return is Claude's queue-submit: it stays an Enter, as before this lane.
  func testCtrlXThenReturnStaysAnEnter() {
    XCTAssertEqual(kinds([Self.ctrlX, "\r"]), [.chordPrefix, .enter])
    XCTAssertEqual(kinds(["\u{18}", "\r"]), [.chordPrefix, .enter])
  }

  // MARK: The kinds

  /// ⟲ A send-now and a chord prefix are the user's input, never a text edit (an empty box after them says nothing of
  /// what they did), and a locked pane drops them as it drops an Enter.
  func testSendNowAndChordPrefixAreUserInputAndTheLockDropsThem() {
    for kind in [PaneInputKind.sendNow, .chordPrefix] {
      XCTAssertTrue(kind.isUserInput, "\(kind)")
      XCTAssertFalse(kind.isTextEdit, "\(kind)")
      XCTAssertTrue(kind.isDroppedByInputLock, "\(kind)")
    }
    var router = PaneInputRouter()
    router.setLocked(true)
    XCTAssertEqual(router.route(Data(Self.ctrlReturn.utf8)), .dropLocked(.sendNow))
    router.setLocked(false)
    XCTAssertEqual(router.route(Data(Self.ctrlX.utf8)), .forward(.chordPrefix))
    XCTAssertEqual(router.route(Data(Self.ctrlS.utf8)), .forward(.sendNow))
  }

  /// ⟲ (review-sendnow LOW-1) A Ctrl-X the input lock dropped never reached Claude, so it starts no chord: the Ctrl-S
  /// after the unlock is Claude's stash, a key (MX5). A write dropped after a Ctrl-X that went through ends the wait
  /// too (fail closed). The control: both through, the chord.
  func testADroppedWriteStartsNoChord() {
    var dropped = PaneInputRouter()
    dropped.setLocked(true)
    XCTAssertEqual(dropped.route(Data(Self.ctrlX.utf8)), .dropLocked(.chordPrefix))
    dropped.setLocked(false)
    XCTAssertEqual(dropped.route(Data(Self.ctrlS.utf8)), .forward(.key))

    var between = PaneInputRouter()
    XCTAssertEqual(between.route(Data(Self.ctrlX.utf8)), .forward(.chordPrefix))
    between.setLocked(true)
    XCTAssertEqual(between.route(Data("\u{1B}[<0;12;5M".utf8)), .dropLocked(.mouse))
    between.setLocked(false)
    XCTAssertEqual(between.route(Data(Self.ctrlS.utf8)), .forward(.key))

    var control = PaneInputRouter()
    XCTAssertEqual(control.route(Data(Self.ctrlX.utf8)), .forward(.chordPrefix))
    XCTAssertEqual(control.route(Data(Self.ctrlS.utf8)), .forward(.sendNow))
  }

  /// ⟲ A key the lock dropped never reached Claude, so Claude's chord still waits after it: the next key ends it, typing
  /// nothing — and a Ctrl-S then is a key (fail closed).
  func testAKeyDroppedInTheChordLeavesItWaiting() {
    for next in ["b", Self.ctrlS] {
      var router = PaneInputRouter()
      XCTAssertEqual(router.route(Data(Self.ctrlX.utf8)), .forward(.chordPrefix))
      router.setLocked(true)
      XCTAssertEqual(router.route(Data("a".utf8)), .dropLocked(.chordPrefix))
      router.setLocked(false)
      XCTAssertEqual(router.route(Data(next.utf8)), .forward(next == "b" ? .chordPrefix : .key), next.debugDescription)
    }
  }

  /// ⟲ No scroll probe sent a modified Return or Ctrl-X: they may scroll (fail closed), as when they read as keys.
  func testSendNowAndChordPrefixMayScroll() {
    var classifier = PaneInputClassifier()
    for key in [Self.ctrlReturn, Self.ctrlX] {
      let bytes = Data(key.utf8)
      XCTAssertEqual(PaneScrollInput.verdict(bytes, kind: classifier.classify(bytes)), .mayScroll, key.debugDescription)
    }
  }
}
