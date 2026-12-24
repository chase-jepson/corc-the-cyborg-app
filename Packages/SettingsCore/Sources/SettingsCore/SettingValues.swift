import SessionAllocation

/// What the New Session popover starts on.
public enum LaunchKind: String, CaseIterable, Identifiable, Sendable {
  case shell
  case agent

  public var id: String { rawValue }
  public var label: String { self == .shell ? "Shell" : "Agent" }
}

/// The terminal font: the first installed Nerd Font, else the system monospaced font (today's
/// behavior, `TerminalFontChoice`) — or one installed family by name.
public enum TerminalFontSetting: Equatable, Sendable {
  case automatic
  case family(String)
}

/// The editor font: the system monospaced font, or one installed family by name (#70).
public enum EditorFontSetting: Equatable, Sendable {
  case automatic
  case family(String)
}

/// What Option does in a NEW terminal pane (A7: never overwrites a pane's ⌥⌘O state). Meta is the
/// 2026-09-29 owner ruling (`TerminalOptionKey.isMetaByDefault`).
public enum OptionKeySetting: String, CaseIterable, Sendable {
  /// ESC-prefixed keys (Claude Code's ⌥P and ⌥T need this).
  case meta
  /// Option composes characters (⌥E then e types é).
  case compose
}

/// The editor's appearance. Light and Dark force it whatever the system appearance is (A12).
public enum EditorThemeSetting: String, CaseIterable, Sendable {
  case automatic
  case light
  case dark
}

/// Shipped defaults (P3: what the app does today, except scrollback) and the ranges numbers clamp to.
public enum SettingDefaults {
  public static let launchKind = LaunchKind.shell
  public static let shellProgram = "zsh"
  public static let defaultProvider = Provider.claude
  /// A11: the owner picked Opus 5.5 on 2026-09-30. Ships as the CLI alias `opus`, which Claude Code
  /// resolves to the latest Opus — so a newer Opus arrives without a Corc change.
  public static let claudeModel = "opus"
  /// A ChatGPT-account Codex refuses bare names like `sol` (400 "not supported"); the full slug is from
  /// `~/.codex/models_cache.json`. Chase: sol is the main model.
  public static let codexModel = "gpt-6-sol"
  public static let terminalFont = TerminalFontSetting.automatic
  /// `NSFont.systemFontSize`, SwiftTerm's size today.
  public static let terminalFontSize = 13
  /// P3/A6: up from SwiftTerm's 500.
  public static let terminalScrollbackLines = 10_000
  public static let terminalOptionKey = OptionKeySetting.meta
  /// `EditorStyle.defaultFontSize`.
  public static let editorFontSize = 13
  public static let editorTheme = EditorThemeSetting.automatic
  public static let editorFont = EditorFontSetting.automatic
  /// VS Code's own defaults (Chase, CT-267, 2026-11-12): a new file indents with 4 spaces, and an
  /// existing file keeps the indentation it already uses.
  public static let editorTabSize = 4
  public static let editorInsertSpaces = true
  public static let editorDetectIndentation = true
  public static let editorWrapsLines = true
  public static let editorShowsLineNumbers = true
  public static let editorAutoSave = false
  public static let waitingAlertsEnabled = true
  public static let showsMenuBarIcon = true

  public static let fontSizeRange = 9...24
  public static let tabSizeRange = 1...16
  /// A6: ~24 B per cell, so 50,000 lines × 120 columns is about 145 MB for one pane.
  public static let scrollbackLinesRange = 1_000...50_000
}
