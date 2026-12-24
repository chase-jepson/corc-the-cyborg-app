import AppKit
import XCTest

@testable import SessionPaneCore

/// Review 2026-09-29: in compose mode (Option not Meta), ⌥←, ⌥→, ⌥⌫ and ⌥↩ sent nothing in a pane.
final class TerminalOptionKeyTests: XCTestCase {
  private let option = NSEvent.ModifierFlags.option
  /// What AppKit puts on an arrow key's event.
  private let arrowOption: NSEvent.ModifierFlags = [.option, .function, .numericPad]

  private func bytes(_ keyCode: UInt16, _ flags: NSEvent.ModifierFlags, isMeta: Bool = false) -> [UInt8]? {
    TerminalOptionKey.wordEditingBytes(keyCode: keyCode, modifierFlags: flags.rawValue, isMeta: isMeta)
  }

  func testOptionWordKeysSendWhatTerminalAppSends() {
    XCTAssertEqual(bytes(123, arrowOption), [0x1B, 0x62])
    XCTAssertEqual(bytes(124, arrowOption), [0x1B, 0x66])
    XCTAssertEqual(bytes(51, option), [0x1B, 0x7F])
    XCTAssertEqual(bytes(36, option), [0x1B, 0x0D])
  }

  func testCapsLockDoesNotChangeTheKey() {
    XCTAssertEqual(bytes(123, arrowOption.union(.capsLock)), [0x1B, 0x62])
  }

  func testOtherKeysAndModifiersAreLeftToSwiftTerm() {
    XCTAssertNil(bytes(14, option), "⌥E composes a character")
    XCTAssertNil(bytes(123, [.function, .numericPad]), "a plain arrow")
    XCTAssertNil(bytes(123, arrowOption.union(.shift)))
    XCTAssertNil(bytes(123, arrowOption.union(.command)))
    XCTAssertNil(bytes(51, [.option, .control]))
  }

  func testWhileOptionIsMetaSwiftTermHandlesTheKeys() {
    XCTAssertNil(bytes(123, arrowOption, isMeta: true))
    XCTAssertNil(bytes(51, option, isMeta: true))
  }

  func testTheFlagConstantsMatchAppKit() {
    XCTAssertEqual(TerminalOptionKey.optionFlag, NSEvent.ModifierFlags.option.rawValue)
    XCTAssertEqual(TerminalOptionKey.deviceIndependentFlagsMask, NSEvent.ModifierFlags.deviceIndependentFlagsMask.rawValue)
    XCTAssertEqual(
      TerminalOptionKey.passiveFlags, NSEvent.ModifierFlags([.capsLock, .numericPad, .function]).rawValue)
  }

  /// Owner ruling 2026-09-29: Meta by default — Claude's ⌥P / ⌥T need it.
  func testOptionIsMetaByDefault() {
    XCTAssertTrue(TerminalOptionKey.isMetaByDefault)
  }
}
