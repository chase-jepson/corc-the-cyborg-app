/// The modifier keys of a shortcut.
public struct ShortcutModifiers: OptionSet, Hashable, Sendable {
  public let rawValue: Int

  public init(rawValue: Int) { self.rawValue = rawValue }

  public static let control = ShortcutModifiers(rawValue: 1 << 0)
  public static let option = ShortcutModifiers(rawValue: 1 << 1)
  public static let shift = ShortcutModifiers(rawValue: 1 << 2)
  public static let command = ShortcutModifiers(rawValue: 1 << 3)

  /// The glyphs in Apple's menu order: ⌃⌥⇧⌘.
  public var display: String {
    let ordered: [(ShortcutModifiers, String)] = [
      (.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘"),
    ]
    return ordered.filter { contains($0.0) }.map(\.1).joined()
  }
}

/// The key of a shortcut, without modifiers.
public enum ShortcutKey: Hashable, Sendable {
  /// A letter, digit or punctuation key, e.g. `p`, `1`, `?`.
  case character(Character)
  case `return`
  case escape
  case delete
  case tab
  case space
  case leftArrow
  case rightArrow
  case upArrow
  case downArrow

  /// How the key reads after modifier glyphs: `P`, `↩`, `⌫`.
  var glyph: String {
    switch self {
    case .character(let character): character.uppercased()
    case .return: "↩"
    case .escape: "⎋"
    case .delete: "⌫"
    case .tab: "⇥"
    case .space: "Space"
    case .leftArrow: "←"
    case .rightArrow: "→"
    case .upArrow: "↑"
    case .downArrow: "↓"
    }
  }

  /// How the key reads alone: `Return`, `Esc`.
  var name: String {
    switch self {
    case .return: "Return"
    case .escape: "Esc"
    case .delete: "Delete"
    case .tab: "Tab"
    default: glyph
    }
  }
}

/// One key combination, e.g. ⇧⌘F.
public struct KeyChord: Hashable, Sendable, CustomStringConvertible {
  public let key: ShortcutKey
  public let modifiers: ShortcutModifiers

  public init(_ key: ShortcutKey, _ modifiers: ShortcutModifiers = []) {
    self.key = key
    self.modifiers = modifiers
  }

  /// A character key: `KeyChord("f", [.command, .shift])`.
  public init(_ character: Character, _ modifiers: ShortcutModifiers = []) {
    self.init(.character(character), modifiers)
  }

  /// The canonical text Help shows: modifier glyphs in ⌃⌥⇧⌘ order, then the key (`⇧⌘F`), or the
  /// key's name when there is no modifier (`Return`, `Esc`).
  public var display: String {
    modifiers.isEmpty ? key.name : modifiers.display + key.glyph
  }

  public var description: String { display }
}
