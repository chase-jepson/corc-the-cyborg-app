import Foundation
import XCTest

@testable import SessionPaneCore

/// cl5b (review-cl5d M2): which writes into a pane may move a full-screen Claude's flow off its bottom. An allow-list,
/// fail closed. Harmless everywhere: text, Backspace, Return, a bracketed paste, focus, the terminal's replies, a key
/// release, hover. Harmless only where lane-v1p measured them (Claude 2.1.303): its proven keys and mouse reports, in
/// the kitty forms a CommandOS pane sends and the legacy ones. Everything else — the wheel up, Page Up, a modifier the
/// probe never sent, a byte nothing names — may scroll.
final class PaneScrollInputTests: XCTestCase {
  private typealias Row = (name: String, bytes: String, verdict: PaneScrollInput.Verdict)

  private func misread(_ rows: [Row]) -> [String] {
    var classifier = PaneInputClassifier()
    return rows.compactMap { row in
      let bytes = Data(row.bytes.utf8)
      let found = PaneScrollInput.verdict(bytes, kind: classifier.classify(bytes))
      return found == row.verdict ? nil : "\(row.name): \(found), not \(row.verdict)"
    }
  }

  /// ⟲ Harmless on every version.
  func testTheStrictAllowList() {
    let rows: [Row] = [
      ("text", "a", .harmless), ("accented text", "é", .harmless), ("CJK text", "日本", .harmless),
      ("words", "hello world", .harmless), ("Backspace", "\u{7F}", .harmless), ("Return", "\r", .harmless),
      ("kitty Return", "\u{1B}[13u", .harmless),
      ("paste start", "\u{1B}[200~", .harmless), ("paste text", "two\nlines", .harmless), ("paste end", "\u{1B}[201~", .harmless),
      ("a whole paste, one write", "\u{1B}[200~Corc message 0f1e\u{1B}[201~", .harmless),
      ("focus in", "\u{1B}[I", .harmless), ("focus out", "\u{1B}[O", .harmless),
      ("cursor position", "\u{1B}[12;40R", .harmless), ("device attributes", "\u{1B}[?62;22c", .harmless),
      ("secondary attributes", "\u{1B}[>0;276;0c", .harmless), ("theme report dark", "\u{1B}[?997;1n", .harmless),
      ("theme report light", "\u{1B}[?997;2n", .harmless), ("mode report", "\u{1B}[?2026;2$y", .harmless),
      ("kitty flags", "\u{1B}[?0u", .harmless), ("OSC color", "\u{1B}]11;rgb:0000/0000/0000\u{1B}\\", .harmless),
      ("kitty key release", "\u{1B}[97;1:3u", .harmless),
      ("hover", "\u{1B}[<35;10;5M", .harmless), ("hover with Shift", "\u{1B}[<39;80;24M", .harmless),
    ]
    XCTAssertEqual(misread(rows), [])
  }

  /// ⟲ lane-v1p: harmless on 2.1.303 only, kitty and legacy forms — the wheel down, the clicks and the left drag,
  /// Esc, Shift-Tab, the arrows, Home, End, Tab and the editing keys.
  func testTheProvenList() {
    let rows: [(String, String)] = [
      ("Esc", "\u{1B}"), ("kitty Esc", "\u{1B}[27u"), ("Shift-Tab", "\u{1B}[Z"), ("kitty Shift-Tab", "\u{1B}[9;2u"),
      ("up", "\u{1B}[A"), ("down", "\u{1B}[B"), ("right", "\u{1B}[C"), ("left", "\u{1B}[D"), ("Home", "\u{1B}[H"),
      ("End", "\u{1B}[F"), ("Tab", "\t"), ("Ctrl-U", "\u{15}"), ("kitty Ctrl-U", "\u{1B}[117;5u"), ("Ctrl-W", "\u{17}"),
      ("kitty Ctrl-W", "\u{1B}[119;5u"), ("Ctrl-H", "\u{08}"), ("kitty Ctrl-H", "\u{1B}[104;5u"), ("Delete", "\u{1B}[3~"),
      ("Ctrl-A", "\u{01}"), ("kitty Ctrl-A", "\u{1B}[97;5u"), ("Ctrl-E", "\u{05}"), ("kitty Ctrl-E", "\u{1B}[101;5u"),
      ("Ctrl-K", "\u{0B}"), ("kitty Ctrl-K", "\u{1B}[107;5u"), ("Meta-b", "\u{1B}b"), ("kitty Meta-b", "\u{1B}[98;3u"),
      ("Meta-f", "\u{1B}f"), ("kitty Meta-f", "\u{1B}[102;3u"), ("Ctrl-C", "\u{03}"), ("kitty Ctrl-C", "\u{1B}[99;5u"),
      ("Ctrl-L", "\u{0C}"), ("kitty Ctrl-L", "\u{1B}[108;5u"),
      ("wheel down", "\u{1B}[<65;10;5M"), ("left press", "\u{1B}[<0;10;5M"), ("left release", "\u{1B}[<0;10;5m"),
      ("middle press", "\u{1B}[<1;3;4M"), ("middle release", "\u{1B}[<1;3;4m"), ("right press", "\u{1B}[<2;3;4M"),
      ("right release", "\u{1B}[<2;3;4m"), ("left drag", "\u{1B}[<32;10;6M"),
    ]
    XCTAssertEqual(misread(rows.map { ($0.0, $0.1, .harmlessWhereProven) }), [])
  }

  /// ⟲ May scroll on every version: the wheel up and Page Up (lane-v1p: the only two that left the bottom), every
  /// wheel report with a modifier, Page Up in any form, modifier forms of the other movement keys, F-keys, the
  /// view-changers (Ctrl-O, Ctrl-R), Meta-Backspace, other mouse forms, and bytes nothing names.
  func testEverythingElseMayScroll() {
    let rows: [Row] = [
      ("wheel up", "\u{1B}[<64;10;5M", .mayScroll), ("Shift wheel up", "\u{1B}[<68;10;5M", .mayScroll),
      ("Meta wheel up", "\u{1B}[<72;10;5M", .mayScroll), ("Ctrl wheel up", "\u{1B}[<80;10;5M", .mayScroll),
      ("Shift wheel down", "\u{1B}[<69;10;5M", .mayScroll), ("wheel left", "\u{1B}[<66;10;5M", .mayScroll),
      ("Shift click", "\u{1B}[<4;10;5M", .mayScroll), ("right drag", "\u{1B}[<34;10;6M", .mayScroll),
      ("a wheel release", "\u{1B}[<65;10;5m", .mayScroll),
      ("X10 wheel up", "\u{1B}[M" + String(UnicodeScalar(32 + 64)) + "**", .mayScroll),
      ("X10 hover", "\u{1B}[M" + String(UnicodeScalar(32 + 35)) + "**", .mayScroll),
      ("urxvt wheel", "\u{1B}[96;10;5M", .mayScroll),
      ("Page Up", "\u{1B}[5~", .mayScroll), ("Shift Page Up", "\u{1B}[5;2~", .mayScroll),
      ("Page Down", "\u{1B}[6~", .mayScroll), ("Ctrl Home", "\u{1B}[1;5H", .mayScroll),
      ("Shift up", "\u{1B}[1;2A", .mayScroll), ("Ctrl End", "\u{1B}[1;5F", .mayScroll),
      ("SS3 up", "\u{1B}OA", .mayScroll), ("F1", "\u{1B}OP", .mayScroll), ("F5", "\u{1B}[15~", .mayScroll),
      ("Ctrl-O", "\u{0F}", .mayScroll), ("kitty Ctrl-O", "\u{1B}[111;5u", .mayScroll), ("Ctrl-R", "\u{12}", .mayScroll),
      ("kitty Ctrl-R", "\u{1B}[114;5u", .mayScroll), ("Meta-Backspace", "\u{1B}\u{7F}", .mayScroll),
      ("Ctrl-J", "\n", .mayScroll), ("text and Return", "a\r", .mayScroll), ("a C1 control", "\u{85}", .mayScroll),
      ("a private-use key", "\u{F702}", .mayScroll), ("an unknown CSI", "\u{1B}[42~", .mayScroll),
      ("an unknown final", "\u{1B}[3;4x", .mayScroll),
    ]
    XCTAssertEqual(misread(rows), [])
  }

  /// ⟲ CommandOS's own injector writes read the same way (`PromptInjection`, `MonitorInjectionPane.paste`): the line
  /// and the body as one paste write each, the CR, and the lone paste end after a timed-out paste — every one
  /// harmless on every version (lane-v1p Z7: they never moved the flow up; CommandOS writes no draft erase).
  func testTheInjectorsBytesAreHarmlessEverywhere() {
    var classifier = PaneInputClassifier()
    for write in ["\u{1B}[200~Corc message A1B2 from claude·personal·haiku\u{1B}[201~", "\u{1B}[200~body\nlines\u{1B}[201~", "\r", "\u{1B}[201~"] {
      let bytes = Data(write.utf8)
      XCTAssertEqual(PaneScrollInput.verdict(bytes, kind: classifier.classify(bytes)), .harmless, write)
    }
  }
}
