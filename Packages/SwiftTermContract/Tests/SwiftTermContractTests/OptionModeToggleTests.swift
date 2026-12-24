import AppKit
import SessionPaneCore
import SwiftTerm
import XCTest

/// Q23 (A2): the `⌥ Compose` chip depends on how SwiftTerm switches a pane's Option key. SwiftTerm
/// flips `optionAsMetaKey` inside its own `keyDown` on ⌥⌘O and tells no one; it matches "o" in
/// `charactersIgnoringModifiers` (so the physical key depends on the layout), and it has a second
/// toggle in its kitty keyboard path. `PaneComposeModes` therefore re-reads the view after every
/// key-down. These tests pin those facts on a real `TerminalView`, in both key paths.
@MainActor
final class OptionModeToggleTests: XCTestCase {
  private final class Discard: NSObject, TerminalViewDelegate {
    func send(source: TerminalView, data: ArraySlice<UInt8>) {}
    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {}
    func setTerminalTitle(source: TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func scrolled(source: TerminalView, position: Double) {}
    func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {}
    func clipboardCopy(source: TerminalView, content: Data) {}
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
  }

  @MainActor
  private final class Turns {
    var pending: [@MainActor @Sendable () -> Void] = []

    func runAll() {
      while !pending.isEmpty {
        let work = pending
        pending = []
        work.forEach { $0() }
      }
    }
  }

  private enum KeyPath: CaseIterable {
    case legacy
    /// A program asked for kitty keyboard reporting (CSI > 1 u), as some TUIs do.
    case kitty
  }

  private let delegate = Discard()

  /// A pane's view as `TerminalViewStore` makes it: Option is Meta by default.
  private func paneView(_ path: KeyPath) -> TerminalView {
    let view = TerminalView(frame: NSRect(x: 0, y: 0, width: 640, height: 400))
    view.optionAsMetaKey = TerminalOptionKey.isMetaByDefault
    view.terminalDelegate = delegate
    if path == .kitty {
      view.feed(text: "\u{1B}[>1u")
    }
    return view
  }

  /// The "o" key (key code 31 on US QWERTY) with `flags`.
  private func key(
    _ flags: NSEvent.ModifierFlags, keyCode: UInt16 = 31, typing letter: String = "o"
  ) -> NSEvent {
    NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
      characters: flags.contains(.command) ? letter : "ø", charactersIgnoringModifiers: letter, isARepeat: false,
      keyCode: keyCode)!
  }

  func testTheKittyPathIsReallyOn() {
    XCTAssertFalse(paneView(.kitty).getTerminal().keyboardEnhancementFlags.isEmpty)
    XCTAssertTrue(paneView(.legacy).getTerminal().keyboardEnhancementFlags.isEmpty)
  }

  func testCommandOptionOFlipsTheViewAndFlipsItBack() {
    for path in KeyPath.allCases {
      let view = paneView(path)
      XCTAssertTrue(view.optionAsMetaKey, "\(path) starts as Meta")
      view.keyDown(with: key([.option, .command]))
      XCTAssertFalse(view.optionAsMetaKey, "\(path): ⌥⌘O did not switch to compose")
      view.keyDown(with: key([.option, .command]))
      XCTAssertTrue(view.optionAsMetaKey, "\(path): ⌥⌘O did not switch back to Meta")
    }
  }

  func testOptionOAloneDoesNotFlip() {
    for path in KeyPath.allCases {
      let view = paneView(path)
      view.keyDown(with: key(.option))
      XCTAssertTrue(view.optionAsMetaKey, "\(path): ⌥O switched the Option mode")
    }
  }

  /// SwiftTerm matches the typed letter, not the key: on a layout where another key types "o" (Dvorak
  /// puts it on US-QWERTY's S key, code 1), that key flips it, and the QWERTY O key does not. So the
  /// app must not match a key code, or even a letter, to know when to look.
  func testTheToggleFollowsTheLayoutNotTheKeyCode() {
    for path in KeyPath.allCases {
      let flipped = paneView(path)
      flipped.keyDown(with: key([.option, .command], keyCode: 1, typing: "o"))
      XCTAssertFalse(flipped.optionAsMetaKey, "\(path): the key that types o did not flip it")

      let kept = paneView(path)
      kept.keyDown(with: key([.option, .command], keyCode: 31, typing: "r"))
      XCTAssertTrue(kept.optionAsMetaKey, "\(path): the QWERTY O key flipped it on another layout")
    }
  }

  /// The app's rule against a real view: re-read on the next turn after the key-down, and the map
  /// follows the view in both key paths.
  func testTheComposeMapFollowsARealViewThroughBothToggles() {
    for path in KeyPath.allCases {
      let turns = Turns()
      let modes = PaneComposeModes(nextTurn: { [turns] work in turns.pending.append(work) })
      let id = UUID()
      let view = paneView(path)
      modes.paneAppeared(id) { [weak view] in view?.optionAsMetaKey }
      turns.runAll()
      XCTAssertFalse(modes.isComposing(id), "\(path) starts as Meta")

      modes.keyDownWillReach(id) { [weak view] in view?.optionAsMetaKey }
      view.keyDown(with: key([.option, .command]))
      turns.runAll()
      XCTAssertTrue(modes.isComposing(id), "\(path): the map missed the switch to compose")

      modes.keyDownWillReach(id) { [weak view] in view?.optionAsMetaKey }
      view.keyDown(with: key([.option, .command]))
      turns.runAll()
      XCTAssertFalse(modes.isComposing(id), "\(path): the map missed the switch back")
    }
  }
}
