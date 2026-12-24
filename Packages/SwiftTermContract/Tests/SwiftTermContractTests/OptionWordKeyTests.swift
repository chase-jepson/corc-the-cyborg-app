import AppKit
import SessionPaneCore
import SwiftTerm
import XCTest

/// A pane's Option key is Meta by default (`TerminalOptionKey.isMetaByDefault`; Claude's ⌥P / ⌥T need
/// it), and SwiftTerm's ⌥⌘O toggles a pane to compose characters. In compose mode SwiftTerm sends nothing
/// for ⌥←, ⌥→, ⌥⌫ and ⌥↩ (review 2026-09-29), so `TerminalViewStore` catches those four keys first and
/// sends `TerminalOptionKey.wordEditingBytes` through the view. Word editing must work in BOTH modes;
/// checked against a real `TerminalView` configured as the store configures it.
@MainActor
final class OptionWordKeyTests: XCTestCase {
  private final class Capture: NSObject, TerminalViewDelegate {
    var sent: [UInt8] = []
    func send(source: TerminalView, data: ArraySlice<UInt8>) { sent.append(contentsOf: data) }
    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {}
    func setTerminalTitle(source: TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func scrolled(source: TerminalView, position: Double) {}
    func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {}
    func clipboardCopy(source: TerminalView, content: Data) {}
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
  }

  private struct Key {
    let keyCode: UInt16
    let characters: String
    let charactersIgnoringModifiers: String
    let flags: NSEvent.ModifierFlags

    init(keyCode: UInt16, characters: String, ignoringModifiers: String? = nil, flags: NSEvent.ModifierFlags) {
      self.keyCode = keyCode
      self.characters = characters
      self.charactersIgnoringModifiers = ignoringModifiers ?? characters
      self.flags = flags
    }
  }

  /// Arrow keys always carry the function and numeric-pad flags.
  private let optionLeft = Key(keyCode: 123, characters: "\u{F702}", flags: [.option, .function, .numericPad])
  private let optionRight = Key(keyCode: 124, characters: "\u{F703}", flags: [.option, .function, .numericPad])
  private let optionDelete = Key(keyCode: 51, characters: "\u{7F}", flags: .option)
  private let optionReturn = Key(keyCode: 36, characters: "\r", flags: .option)
  private var wordKeys: [(Key, [UInt8])] {
    [(optionLeft, [0x1B, 0x62]), (optionRight, [0x1B, 0x66]), (optionDelete, [0x1B, 0x7F]), (optionReturn, [0x1B, 0x0D])]
  }

  private func event(_ key: Key) -> NSEvent {
    NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: key.flags, timestamp: 0, windowNumber: 0, context: nil,
      characters: key.characters, charactersIgnoringModifiers: key.charactersIgnoringModifiers, isARepeat: false,
      keyCode: key.keyCode)!
  }

  /// A pane's view as `TerminalViewStore.view(for:)` configures it — then, for `isMeta: false`, toggled
  /// to compose mode as ⌥⌘O does.
  private func paneView(_ capture: Capture, isMeta: Bool = TerminalOptionKey.isMetaByDefault) -> TerminalView {
    let view = TerminalView(frame: NSRect(x: 0, y: 0, width: 640, height: 400))
    view.optionAsMetaKey = TerminalOptionKey.isMetaByDefault
    view.terminalDelegate = capture
    if view.optionAsMetaKey != isMeta { view.optionAsMetaKey.toggle() }
    return view
  }

  /// What reaches the PTY when SwiftTerm alone handles `key`.
  private func swiftTermAlone(_ key: Key, isMeta: Bool) -> [UInt8] {
    let capture = Capture()
    paneView(capture, isMeta: isMeta).keyDown(with: event(key))
    return capture.sent
  }

  /// What reaches the PTY with `TerminalViewStore`'s key monitor in front of SwiftTerm.
  private func withStoreMonitor(_ key: Key, isMeta: Bool) -> [UInt8] {
    let capture = Capture()
    let view = paneView(capture, isMeta: isMeta)
    let keyEvent = event(key)
    if let bytes = TerminalOptionKey.wordEditingBytes(
      keyCode: keyEvent.keyCode, modifierFlags: keyEvent.modifierFlags.rawValue, isMeta: view.optionAsMetaKey)
    {
      view.send(bytes)
    } else {
      view.keyDown(with: keyEvent)
    }
    return capture.sent
  }

  func testSwiftTermSendsNothingForOptionWordKeysInComposeMode() {
    for (key, _) in wordKeys {
      XCTAssertEqual(swiftTermAlone(key, isMeta: false), [], "keyCode \(key.keyCode)")
    }
  }

  func testWordKeysSendTheSameBytesInBothModes() {
    for isMeta in [true, false] {
      for (key, expected) in wordKeys {
        XCTAssertEqual(withStoreMonitor(key, isMeta: isMeta), expected, "keyCode \(key.keyCode), Meta \(isMeta)")
      }
    }
  }

  /// Claude's ⌥P (model picker) reaches it as Meta-p in a default pane.
  func testADefaultPaneSendsMetaForOptionLetters() {
    let optionP = Key(keyCode: 35, characters: "\u{3C0}", ignoringModifiers: "p", flags: .option)
    XCTAssertEqual(withStoreMonitor(optionP, isMeta: TerminalOptionKey.isMetaByDefault), [0x1B, 0x70])
  }

  /// In compose mode ⌥E still reaches SwiftTerm as a character key (the acute dead key), not as Meta.
  func testComposeModeStillComposes() {
    let optionE = Key(keyCode: 14, characters: "\u{B4}", ignoringModifiers: "e", flags: .option)
    XCTAssertNotEqual(withStoreMonitor(optionE, isMeta: false).first, 0x1B)
  }
}
