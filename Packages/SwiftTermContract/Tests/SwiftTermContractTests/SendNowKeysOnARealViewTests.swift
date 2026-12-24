import AppKit
import SessionPaneCore
import SwiftTerm
import XCTest

/// lane-sendnow against a real SwiftTerm 1.18.0 `TerminalView`, as a Claude pane's view runs once Claude 2.1.310 pushed
/// kitty keyboard flags 5 (`CSI > 5 u`): the bytes each key sends, and how the tap reads them through `PaneInputRouter`.
/// Claude's send-now chord — Ctrl-Return, Ctrl-X Ctrl-S — reads as `.sendNow`, Caps Lock or not; Return as an Enter,
/// Caps Lock too; the newline keys (Shift-, Option-Return, Ctrl-J) as keys.
@MainActor
final class SendNowKeysOnARealViewTests: XCTestCase {
  private final class Routed: NSObject, TerminalViewDelegate {
    var router = PaneInputRouter()
    var forwarded: [(kind: PaneInputKind, bytes: Data)] = []

    func send(source: TerminalView, data: ArraySlice<UInt8>) {
      if case .forward(let kind) = router.route(Data(data)) { forwarded.append((kind, Data(data))) }
    }

    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {}
    func setTerminalTitle(source: TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func scrolled(source: TerminalView, position: Double) {}
    func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {}
    func clipboardCopy(source: TerminalView, content: Data) {}
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
  }

  private struct Key {
    let name: String
    let characters: String
    var ignoring: String?
    let keyCode: UInt16
    var flags: NSEvent.ModifierFlags = []
  }

  private static let returnCode: UInt16 = 36
  private static let ctrlReturn = Key(name: "Ctrl-Return", characters: "\r", keyCode: returnCode, flags: .control)
  private static let ctrlX = Key(name: "Ctrl-X", characters: "\u{18}", ignoring: "x", keyCode: 7, flags: .control)
  private static let ctrlS = Key(name: "Ctrl-S", characters: "\u{13}", ignoring: "s", keyCode: 1, flags: .control)

  /// What the view sent for `keys`, routed, with kitty flags 5 pushed (`isKitty`) or none: the user's input only.
  private func typed(_ keys: [Key], isKitty: Bool = true) -> [(kind: PaneInputKind, bytes: Data)] {
    let routed = Routed()
    let view = TerminalView(frame: NSRect(x: 0, y: 0, width: 640, height: 400))
    view.optionAsMetaKey = TerminalOptionKey.isMetaByDefault
    view.terminalDelegate = routed
    if isKitty {
      routed.router.willFeed(isAnswered: false)
      view.feed(byteArray: Array("\u{1B}[>5u".utf8)[...])
      routed.router.didFeed()
    }
    for key in keys {
      for type in [NSEvent.EventType.keyDown, .keyUp] {
        let event = NSEvent.keyEvent(
          with: type, location: .zero, modifierFlags: key.flags, timestamp: 0, windowNumber: 0, context: nil,
          characters: key.characters, charactersIgnoringModifiers: key.ignoring ?? key.characters, isARepeat: false,
          keyCode: key.keyCode)!
        if type == .keyDown { view.keyDown(with: event) } else { view.keyUp(with: event) }
      }
    }
    return routed.forwarded.filter { $0.kind.isUserInput }
  }

  private func shown(_ inputs: [(kind: PaneInputKind, bytes: Data)]) -> String {
    inputs.map { "\($0.kind) \(String(decoding: $0.bytes, as: UTF8.self).debugDescription)" }.joined(separator: ", ")
  }

  /// ⟲ Ctrl-Return is `CSI 13;5u` on the real view: the send-now chord. With Caps Lock on it is `CSI 13;69u`, and still
  /// the chord.
  func testCtrlReturnOnARealViewIsSendNow() {
    let plain = typed([Self.ctrlReturn])
    XCTAssertEqual(plain.map(\.bytes), [Data("\u{1B}[13;5u".utf8)], shown(plain))
    XCTAssertEqual(plain.map(\.kind), [.sendNow])
    var locked = Self.ctrlReturn
    locked.flags.insert(.capsLock)
    let withLock = typed([locked])
    XCTAssertEqual(withLock.map(\.bytes), [Data("\u{1B}[13;69u".utf8)], shown(withLock))
    XCTAssertEqual(withLock.map(\.kind), [.sendNow])
  }

  /// ⟲ Ctrl-X then Ctrl-S on the real view, kitty and legacy: a chord prefix, then the send-now chord.
  func testCtrlXCtrlSOnARealViewIsSendNow() {
    let kitty = typed([Self.ctrlX, Self.ctrlS])
    XCTAssertEqual(kitty.map(\.bytes), [Data("\u{1B}[120;5u".utf8), Data("\u{1B}[115;5u".utf8)], shown(kitty))
    XCTAssertEqual(kitty.map(\.kind), [.chordPrefix, .sendNow])
    let legacy = typed([Self.ctrlX, Self.ctrlS], isKitty: false)
    XCTAssertEqual(legacy.map(\.bytes), [Data([0x18]), Data([0x13])], shown(legacy))
    XCTAssertEqual(legacy.map(\.kind), [.chordPrefix, .sendNow])
  }

  /// ⟲ Return is an Enter on the real view, with Caps Lock on too (`CSI 13;65u`: before lane-sendnow it read as a key,
  /// and a prompt sent so held every message).
  func testReturnOnARealViewIsAnEnterWithCapsLockToo() {
    let plain = typed([Key(name: "Return", characters: "\r", keyCode: Self.returnCode)])
    XCTAssertEqual(plain.map(\.kind), [.enter], shown(plain))
    let locked = typed([Key(name: "Caps Lock Return", characters: "\r", keyCode: Self.returnCode, flags: .capsLock)])
    XCTAssertEqual(locked.map(\.bytes), [Data("\u{1B}[13;65u".utf8)], shown(locked))
    XCTAssertEqual(locked.map(\.kind), [.enter])
  }

  /// ⟲ The newline keys on the real view stay keys: Shift-Return, Option-Return, Ctrl-J, and Shift-Return with Caps Lock.
  func testTheNewlineKeysOnARealViewStayKeys() {
    let newlines = [
      Key(name: "Shift-Return", characters: "\r", keyCode: Self.returnCode, flags: .shift),
      Key(name: "Option-Return", characters: "\r", keyCode: Self.returnCode, flags: .option),
      Key(name: "Ctrl-J", characters: "\n", ignoring: "j", keyCode: 38, flags: .control),
      Key(name: "Caps Lock Shift-Return", characters: "\r", keyCode: Self.returnCode, flags: [.shift, .capsLock]),
    ]
    for key in newlines {
      let inputs = typed([key])
      XCTAssertEqual(inputs.count, 1, "\(key.name): \(shown(inputs))")
      XCTAssertEqual(inputs.map(\.kind), [.key], "\(key.name): \(shown(inputs))")
    }
  }
}
