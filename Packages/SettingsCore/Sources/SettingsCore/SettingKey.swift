/// Every v1 setting's `UserDefaults` key (A2). This list IS the reset scope (A5): reset removes these
/// keys and no other. Usage on/off and the 75/90 % alerts are not here — they stay `commandos.usage.*`,
/// owned by `UsageStore` (A4).
public enum SettingKey: String, CaseIterable, Sendable {
  // General
  case launchKind = "commandos.settings.general.launchKind"
  case shellProgram = "commandos.settings.general.shellProgram"
  /// The app theme (themes plan §4).
  case appTheme = "commandos.settings.general.appTheme"
  /// Settings ▸ General "Show Corc in the menu bar" (#85). On by default.
  case showMenuBarIcon = "commandos.settings.general.showMenuBarIcon"
  // Agents
  case defaultProvider = "commandos.settings.agents.defaultProvider"
  case claudeModel = "commandos.settings.agents.claudeModel"
  case codexModel = "commandos.settings.agents.codexModel"
  // Terminal (wired by SH2)
  case terminalFontFamily = "commandos.settings.terminal.fontFamily"
  case terminalFontSize = "commandos.settings.terminal.fontSize"
  case terminalScrollbackLines = "commandos.settings.terminal.scrollbackLines"
  case terminalOptionKey = "commandos.settings.terminal.optionKey"
  // Editor (wired by SH3)
  case editorFontSize = "commandos.settings.editor.fontSize"
  /// The editor font family; missing or blank is Automatic (#70, CT-262).
  case editorFontFamily = "commandos.settings.editor.fontFamily"
  /// Spaces one indent level is worth, and the width of a Tab (#70, CT-267).
  case editorTabSize = "commandos.settings.editor.tabSize"
  case editorInsertSpaces = "commandos.settings.editor.insertSpaces"
  case editorDetectIndentation = "commandos.settings.editor.detectIndentation"
  case editorTheme = "commandos.settings.editor.theme"
  case editorWrapLines = "commandos.settings.editor.wrapLines"
  case editorLineNumbers = "commandos.settings.editor.lineNumbers"
  case editorAutoSave = "commandos.settings.editor.autoSave"
  // Files
  case filesHiddenNames = "commandos.settings.files.hiddenNames"
  // Notifications
  case waitingAlerts = "commandos.settings.notifications.waitingAlerts"
  // Automation (core-three plan §4–§7; F6 builds the tab)
  case automationRotation = "commandos.settings.automation.rotation"
  case automationRotationPendingPercent = "commandos.settings.automation.rotationPendingPercent"
  case automationRotationForcePercent = "commandos.settings.automation.rotationForcePercent"
  /// 0 or missing is off.
  case automationRotationTokenCap = "commandos.settings.automation.rotationTokenCap"
  case automationRotationNoticeMinutes = "commandos.settings.automation.rotationNoticeMinutes"
  case automationRotationBudgetTurns = "commandos.settings.automation.rotationBudgetTurns"
  case automationRotationBudgetWorkingMinutes = "commandos.settings.automation.rotationBudgetWorkingMinutes"
  case automationClaudeStatusLine = "commandos.settings.automation.claudeStatusLine"
  case automationMessages = "commandos.settings.automation.messages"
  case automationLimitPolicy = "commandos.settings.automation.limitPolicy"
  case automationPreemptPercent = "commandos.settings.automation.preemptPercent"
  case automationPreemptAutomatic = "commandos.settings.automation.preemptAutomatic"
  case automationUsageMovesPerDay = "commandos.settings.automation.usageMovesPerDay"
  /// `["claude 2.1.293", …]`.
  case automationAllowedVersions = "commandos.settings.automation.allowedVersions"
  /// Settings ▸ Automation's "Type into Codex sessions" (CX7). A new name on purpose: the old key,
  /// `commandos.settings.automation.codexWritesEnabled`, could only have come from a `defaults write`, and that is not a
  /// click, so nothing reads it any more (Chase, 2026-11-01: off on `main` and in every install until #17 passes and he says yes).
  case automationCodexWritesEnabled = "commandos.settings.automation.typeIntoCodexSessions"
  /// The Codex limit "continue"'s own switch (CX5): sealed as the Codex write flag is.
  case automationCodexLimitContinue = "commandos.settings.automation.codexLimitContinue"
  // Corc (step 6 plan §4.8, T8; I0 adds the keys, U1 and U4 wire them)
  case corcShow = "commandos.settings.corc.show"
  case corcFloatWhenMinimized = "commandos.settings.corc.floatWhenMinimized"
  case corcAlwaysOnTopWhileFloating = "commandos.settings.corc.alwaysOnTopWhileFloating"
  case corcShowAsksInBubble = "commandos.settings.corc.showAsksInBubble"
  case corcSounds = "commandos.settings.corc.sounds"
  case corcAnimate = "commandos.settings.corc.animate"
  case corcSize = "commandos.settings.corc.size"

  /// The automation keys, in order: Settings ▸ Automation's.
  public static let automation = allCases.filter { $0.rawValue.hasPrefix(automationPrefix) }
  static let automationPrefix = "commandos.settings.automation."

  /// The Corc keys, in order: Settings ▸ Corc's.
  public static let corc = allCases.filter { $0.rawValue.hasPrefix(corcPrefix) }
  static let corcPrefix = "commandos.settings.corc."
}

/// One setting a write or a reset changed, as `SettingsStore.onChange` reports it.
public struct SettingChange: Equatable, Sendable {
  public let key: SettingKey
  /// Reset Settings made the change, not an edit. A consumer may hold back what only an edit should
  /// start (N6: a reset that turns waiting alerts back on does not prompt for permission).
  public let isReset: Bool

  public init(key: SettingKey, isReset: Bool) {
    self.key = key
    self.isReset = isReset
  }
}
