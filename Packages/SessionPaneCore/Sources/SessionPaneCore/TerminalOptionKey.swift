/// How the Option key behaves in terminal panes.
public enum TerminalOptionKey {
  /// THE default for every pane: Option is Meta (ESC-prefixed keys). Claude Code's ⌥P and ⌥T
  /// shortcuts need Meta, and Chase types English in terminals (owner ruling 2026-09-29). SwiftTerm's
  /// ⌥⌘O toggles one pane to compose characters instead (⌥E then e types é).
  public static let isMetaByDefault = true

  /// In compose mode (Option not Meta), SwiftTerm 1.18 sends NOTHING for ⌥←, ⌥→, ⌥⌫ and ⌥↩ — it logs
  /// "Unhandled selector moveWordLeft:" and the like. Send ESC b, ESC f, ESC DEL, ESC CR instead: the
  /// same bytes SwiftTerm sends for those keys in Meta mode, so word editing works in both modes.
  /// nil for any other key or modifier combination, or while Option is Meta (SwiftTerm handles the
  /// keys itself then).
  public static func wordEditingBytes(keyCode: UInt16, modifierFlags: UInt, isMeta: Bool) -> [UInt8]? {
    guard !isMeta, modifierFlags & deviceIndependentFlagsMask & ~passiveFlags == optionFlag else { return nil }
    return wordEditingKeys[keyCode]
  }

  /// `NSEvent.ModifierFlags` raw values (stable AppKit ABI), so this stays AppKit-free.
  static let optionFlag: UInt = 1 << 19
  static let deviceIndependentFlagsMask: UInt = 0xFFFF_0000
  /// Caps Lock, and the numeric-pad and function flags that arrow keys always carry.
  static let passiveFlags: UInt = 1 << 16 | 1 << 21 | 1 << 23

  /// macOS virtual key codes.
  private static let wordEditingKeys: [UInt16: [UInt8]] = [
    123: [0x1B, UInt8(ascii: "b")],  // ⌥← word back
    124: [0x1B, UInt8(ascii: "f")],  // ⌥→ word forward
    51: [0x1B, 0x7F],  // ⌥⌫ delete word back
    36: [0x1B, 0x0D],  // ⌥↩
  ]
}
