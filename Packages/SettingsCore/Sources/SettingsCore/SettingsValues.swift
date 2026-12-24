import Foundation
import SessionAllocation
import ThemeCore

/// One snapshot of every setting, each value already valid and in range. Reading turns a missing or
/// unusable stored value (hand-edited, older, out of range, the wrong type) into its default, so no
/// consumer ever sees one.
struct SettingsValues: Equatable {
  var launchKind: LaunchKind
  var shellProgram: String
  var appTheme: ThemeID
  var defaultProvider: Provider
  var claudeModel: String
  var codexModel: String
  var terminalFont: TerminalFontSetting
  var terminalFontSize: Int
  var terminalScrollbackLines: Int
  var terminalOptionKey: OptionKeySetting
  var editorFontSize: Int
  var editorFont: EditorFontSetting
  var editorTabSize: Int
  var editorInsertSpaces: Bool
  var editorDetectIndentation: Bool
  var editorTheme: EditorThemeSetting
  var editorWrapsLines: Bool
  var editorShowsLineNumbers: Bool
  var editorAutoSave: Bool
  var filesHiddenNames: [String]
  var waitingAlertsEnabled: Bool
  var showsMenuBarIcon: Bool
  var automation: AutomationSettings
  var corc: CorcSettings

  static let standard = SettingsValues(
    launchKind: SettingDefaults.launchKind,
    shellProgram: SettingDefaults.shellProgram,
    appTheme: SettingDefaults.appTheme,
    defaultProvider: SettingDefaults.defaultProvider,
    claudeModel: SettingDefaults.claudeModel,
    codexModel: SettingDefaults.codexModel,
    terminalFont: SettingDefaults.terminalFont,
    terminalFontSize: SettingDefaults.terminalFontSize,
    terminalScrollbackLines: SettingDefaults.terminalScrollbackLines,
    terminalOptionKey: SettingDefaults.terminalOptionKey,
    editorFontSize: SettingDefaults.editorFontSize,
    editorFont: SettingDefaults.editorFont,
    editorTabSize: SettingDefaults.editorTabSize,
    editorInsertSpaces: SettingDefaults.editorInsertSpaces,
    editorDetectIndentation: SettingDefaults.editorDetectIndentation,
    editorTheme: SettingDefaults.editorTheme,
    editorWrapsLines: SettingDefaults.editorWrapsLines,
    editorShowsLineNumbers: SettingDefaults.editorShowsLineNumbers,
    editorAutoSave: SettingDefaults.editorAutoSave,
    filesHiddenNames: [],
    waitingAlertsEnabled: SettingDefaults.waitingAlertsEnabled,
    showsMenuBarIcon: SettingDefaults.showsMenuBarIcon,
    automation: .standard,
    corc: .standard)

  private init(
    launchKind: LaunchKind, shellProgram: String, appTheme: ThemeID, defaultProvider: Provider, claudeModel: String,
    codexModel: String, terminalFont: TerminalFontSetting, terminalFontSize: Int, terminalScrollbackLines: Int,
    terminalOptionKey: OptionKeySetting, editorFontSize: Int, editorFont: EditorFontSetting, editorTabSize: Int,
    editorInsertSpaces: Bool, editorDetectIndentation: Bool, editorTheme: EditorThemeSetting,
    editorWrapsLines: Bool, editorShowsLineNumbers: Bool, editorAutoSave: Bool, filesHiddenNames: [String],
    waitingAlertsEnabled: Bool, showsMenuBarIcon: Bool,
    automation: AutomationSettings,
    corc: CorcSettings
  ) {
    self.launchKind = launchKind
    self.shellProgram = shellProgram
    self.appTheme = appTheme
    self.defaultProvider = defaultProvider
    self.claudeModel = claudeModel
    self.codexModel = codexModel
    self.terminalFont = terminalFont
    self.terminalFontSize = terminalFontSize
    self.terminalScrollbackLines = terminalScrollbackLines
    self.terminalOptionKey = terminalOptionKey
    self.editorFontSize = editorFontSize
    self.editorFont = editorFont
    self.editorTabSize = editorTabSize
    self.editorInsertSpaces = editorInsertSpaces
    self.editorDetectIndentation = editorDetectIndentation
    self.editorTheme = editorTheme
    self.editorWrapsLines = editorWrapsLines
    self.editorShowsLineNumbers = editorShowsLineNumbers
    self.editorAutoSave = editorAutoSave
    self.filesHiddenNames = filesHiddenNames
    self.waitingAlertsEnabled = waitingAlertsEnabled
    self.showsMenuBarIcon = showsMenuBarIcon
    self.automation = automation
    self.corc = corc
  }

  /// `object(key)` is the stored plist value for `key`, or nil.
  init(reading object: (SettingKey) -> Any?) {
    self = withoutActuallyEscaping(object) { SettingsValues(reader: StoredReader(object: $0)) }
  }

  private init(reader: StoredReader) {
    let standard = Self.standard
    func text(_ key: SettingKey) -> String? { reader.text(key) }
    func flag(_ key: SettingKey, _ fallback: Bool) -> Bool { reader.flag(key) ?? fallback }
    func number(_ key: SettingKey, _ fallback: Int, _ range: ClosedRange<Int>) -> Int {
      reader.number(key, clampedTo: range) ?? fallback
    }

    self = standard
    launchKind = text(.launchKind).flatMap(LaunchKind.init(rawValue:)) ?? standard.launchKind
    shellProgram = text(.shellProgram).flatMap { try? ShellProgramRule.validate($0).get() } ?? standard.shellProgram
    appTheme = text(.appTheme).flatMap(ThemeID.init(rawValue:)) ?? standard.appTheme
    defaultProvider = text(.defaultProvider).flatMap(Provider.init(rawValue:)) ?? standard.defaultProvider
    claudeModel = text(.claudeModel).flatMap { try? ModelNameRule.validate($0).get() } ?? standard.claudeModel
    codexModel = text(.codexModel).flatMap { try? ModelNameRule.validate($0).get() } ?? standard.codexModel
    terminalFont = text(.terminalFontFamily).map(TerminalFontSetting.family) ?? standard.terminalFont
    terminalFontSize = number(.terminalFontSize, standard.terminalFontSize, SettingDefaults.fontSizeRange)
    terminalScrollbackLines = number(
      .terminalScrollbackLines, standard.terminalScrollbackLines, SettingDefaults.scrollbackLinesRange)
    terminalOptionKey = text(.terminalOptionKey).flatMap(OptionKeySetting.init(rawValue:)) ?? standard.terminalOptionKey
    editorFontSize = number(.editorFontSize, standard.editorFontSize, SettingDefaults.fontSizeRange)
    editorFont = text(.editorFontFamily).map(EditorFontSetting.family) ?? standard.editorFont
    editorTabSize = number(.editorTabSize, standard.editorTabSize, SettingDefaults.tabSizeRange)
    editorInsertSpaces = flag(.editorInsertSpaces, standard.editorInsertSpaces)
    editorDetectIndentation = flag(.editorDetectIndentation, standard.editorDetectIndentation)
    editorTheme = text(.editorTheme).flatMap(EditorThemeSetting.init(rawValue:)) ?? standard.editorTheme
    editorWrapsLines = flag(.editorWrapLines, standard.editorWrapsLines)
    editorShowsLineNumbers = flag(.editorLineNumbers, standard.editorShowsLineNumbers)
    editorAutoSave = flag(.editorAutoSave, standard.editorAutoSave)
    filesHiddenNames = reader.strings(.filesHiddenNames) ?? []
    waitingAlertsEnabled = flag(.waitingAlerts, standard.waitingAlertsEnabled)
    showsMenuBarIcon = flag(.showMenuBarIcon, standard.showsMenuBarIcon)
    automation = AutomationSettings(reading: reader)
    corc = CorcSettings(reading: reader)
    self = normalized()
  }

  /// The same values with the clamps applied, and a blank font family read as automatic. Names are
  /// validated before they get here (`SettingsStore.setShellProgram`, `setModel`).
  func normalized() -> SettingsValues {
    var next = self
    next.terminalFontSize = Self.clamp(terminalFontSize, to: SettingDefaults.fontSizeRange)
    next.editorFontSize = Self.clamp(editorFontSize, to: SettingDefaults.fontSizeRange)
    next.editorTabSize = Self.clamp(editorTabSize, to: SettingDefaults.tabSizeRange)
    next.terminalScrollbackLines = Self.clamp(terminalScrollbackLines, to: SettingDefaults.scrollbackLinesRange)
    next.automation = automation.normalized()
    next.filesHiddenNames = HiddenFileNames.normalized(filesHiddenNames)
    if case .family(let name) = terminalFont {
      let family = name.trimmingCharacters(in: .whitespacesAndNewlines)
      next.terminalFont = family.isEmpty ? .automatic : .family(family)
    }
    if case .family(let name) = editorFont {
      let family = name.trimmingCharacters(in: .whitespacesAndNewlines)
      next.editorFont = family.isEmpty ? .automatic : .family(family)
    }
    return next
  }

  /// What `UserDefaults` holds for `key`.
  func stored(_ key: SettingKey) -> StoredValue {
    switch key {
    case .launchKind: .string(launchKind.rawValue)
    case .shellProgram: .string(shellProgram)
    case .appTheme: .string(appTheme.rawValue)
    case .defaultProvider: .string(defaultProvider.rawValue)
    case .claudeModel: .string(claudeModel)
    case .codexModel: .string(codexModel)
    case .terminalFontFamily:
      if case .family(let name) = terminalFont { .string(name) } else { .string("") }
    case .terminalFontSize: .int(terminalFontSize)
    case .terminalScrollbackLines: .int(terminalScrollbackLines)
    case .terminalOptionKey: .string(terminalOptionKey.rawValue)
    case .editorFontSize: .int(editorFontSize)
    case .editorFontFamily:
      if case .family(let name) = editorFont { .string(name) } else { .string("") }
    case .editorTabSize: .int(editorTabSize)
    case .editorInsertSpaces: .bool(editorInsertSpaces)
    case .editorDetectIndentation: .bool(editorDetectIndentation)
    case .editorTheme: .string(editorTheme.rawValue)
    case .editorWrapLines: .bool(editorWrapsLines)
    case .editorLineNumbers: .bool(editorShowsLineNumbers)
    case .editorAutoSave: .bool(editorAutoSave)
    case .filesHiddenNames: .strings(filesHiddenNames)
    case .waitingAlerts: .bool(waitingAlertsEnabled)
    case .showMenuBarIcon: .bool(showsMenuBarIcon)
    case .automationRotation, .automationRotationPendingPercent, .automationRotationForcePercent,
      .automationRotationTokenCap, .automationRotationNoticeMinutes, .automationRotationBudgetTurns,
      .automationRotationBudgetWorkingMinutes, .automationClaudeStatusLine, .automationMessages,
      .automationLimitPolicy, .automationPreemptPercent, .automationPreemptAutomatic, .automationUsageMovesPerDay,
      .automationAllowedVersions, .automationCodexWritesEnabled:
      automation.stored(key)
    case .automationCodexLimitContinue:
      automation.stored(key)
    case .corcShow, .corcFloatWhenMinimized, .corcAlwaysOnTopWhileFloating, .corcShowAsksInBubble, .corcSounds,
      .corcAnimate, .corcSize:
      corc.stored(key)
    }
  }

  /// The keys whose stored value differs between `self` and `other`, in `SettingKey` order.
  func changedKeys(to other: SettingsValues) -> [SettingKey] {
    SettingKey.allCases.filter { stored($0) != other.stored($0) }
  }

  private static func clamp(_ value: Int, to range: ClosedRange<Int>) -> Int {
    min(max(value, range.lowerBound), range.upperBound)
  }
}

/// What the New Session popover or a new Agents… sheet starts on: one snapshot, taken once as the
/// picker's initial state.
public struct LaunchDefaults: Equatable, Sendable {
  public let launchKind: LaunchKind
  public let shellProgram: String
  public let provider: Provider
  private let claudeModel: String
  private let codexModel: String

  init(_ values: SettingsValues) {
    launchKind = values.launchKind
    shellProgram = values.shellProgram
    provider = values.defaultProvider
    claudeModel = values.claudeModel
    codexModel = values.codexModel
  }

  public func model(for provider: Provider) -> String {
    switch provider {
    case .claude: claudeModel
    case .codex: codexModel
    }
  }
}

/// A plist value one setting is stored as.
enum StoredValue: Equatable {
  case string(String)
  case int(Int)
  case bool(Bool)
  case strings([String])

  var object: Any {
    switch self {
    case .string(let value): value
    case .int(let value): value
    case .bool(let value): value
    case .strings(let value): value
    }
  }
}

/// Reads stored plist values by key. A value of the wrong type reads as nil, so its default applies.
struct StoredReader {
  let object: (SettingKey) -> Any?

  func text(_ key: SettingKey) -> String? { object(key) as? String }

  func flag(_ key: SettingKey) -> Bool? { object(key) as? Bool }

  /// A whole number clamped into `range`; nil when missing or not a number. A stored Bool bridges to
  /// NSNumber too; it is not a number (F3).
  func number(_ key: SettingKey, clampedTo range: ClosedRange<Int>) -> Int? {
    guard let stored = object(key) as? NSNumber, CFGetTypeID(stored) != CFBooleanGetTypeID() else { return nil }
    let value = stored.doubleValue
    guard value.isFinite else { return nil }
    return Int(min(max(value, Double(range.lowerBound)), Double(range.upperBound)).rounded())
  }

  /// A list of strings; nil when missing or when any entry is not a string.
  func strings(_ key: SettingKey) -> [String]? {
    guard let list = object(key) as? [Any] else { return nil }
    let strings = list.compactMap { $0 as? String }
    return strings.count == list.count ? strings : nil
  }
}

extension AutomationSettings {
  /// The stored values, each missing or unusable one read as its default; then normalized.
  init(reading reader: StoredReader) {
    let standard = Self.standard
    // Clamped to their real ranges by `normalized`; this only keeps the conversion from a Double safe.
    let wide = -1_000_000_000...1_000_000_000
    self = standard
    rotation = reader.text(.automationRotation).flatMap(RotationMode.init(rawValue:)) ?? standard.rotation
    rotationPendingPercent =
      reader.number(.automationRotationPendingPercent, clampedTo: wide) ?? standard.rotationPendingPercent
    rotationForcePercent = reader.number(.automationRotationForcePercent, clampedTo: wide) ?? standard.rotationForcePercent
    rotationTokenCap = reader.number(.automationRotationTokenCap, clampedTo: wide).flatMap { $0 > 0 ? $0 : nil }
    rotationNoticeMinutes =
      reader.number(.automationRotationNoticeMinutes, clampedTo: wide) ?? standard.rotationNoticeMinutes
    rotationBudgetTurns = reader.number(.automationRotationBudgetTurns, clampedTo: wide) ?? standard.rotationBudgetTurns
    rotationBudgetWorkingMinutes =
      reader.number(.automationRotationBudgetWorkingMinutes, clampedTo: wide) ?? standard.rotationBudgetWorkingMinutes
    usesClaudeStatusLine = reader.flag(.automationClaudeStatusLine) ?? standard.usesClaudeStatusLine
    messagesEnabled = reader.flag(.automationMessages) ?? standard.messagesEnabled
    limitPolicy = reader.text(.automationLimitPolicy).flatMap(LimitPolicySetting.init(rawValue:)) ?? standard.limitPolicy
    preemptPercent = reader.number(.automationPreemptPercent, clampedTo: wide) ?? standard.preemptPercent
    preemptsAutomatically = reader.flag(.automationPreemptAutomatic) ?? standard.preemptsAutomatically
    usageMovesPerDay = reader.number(.automationUsageMovesPerDay, clampedTo: wide) ?? standard.usageMovesPerDay
    allowedVersions = reader.strings(.automationAllowedVersions).map(AllowedVersions.init(stored:)) ?? standard.allowedVersions
    storedCodexWritesEnabled = reader.flag(.automationCodexWritesEnabled) ?? standard.codexWritesEnabled
    storedCodexLimitContinue = reader.flag(.automationCodexLimitContinue) ?? standard.codexLimitContinue
    self = normalized()
  }

  /// What `UserDefaults` holds for an automation key (`SettingKey.automation`).
  func stored(_ key: SettingKey) -> StoredValue {
    switch key {
    case .automationRotation: .string(rotation.rawValue)
    case .automationRotationPendingPercent: .int(rotationPendingPercent)
    case .automationRotationForcePercent: .int(rotationForcePercent)
    case .automationRotationTokenCap: .int(rotationTokenCap ?? 0)
    case .automationRotationNoticeMinutes: .int(rotationNoticeMinutes)
    case .automationRotationBudgetTurns: .int(rotationBudgetTurns)
    case .automationRotationBudgetWorkingMinutes: .int(rotationBudgetWorkingMinutes)
    case .automationClaudeStatusLine: .bool(usesClaudeStatusLine)
    case .automationMessages: .bool(messagesEnabled)
    case .automationLimitPolicy: .string(limitPolicy.rawValue)
    case .automationPreemptPercent: .int(preemptPercent)
    case .automationPreemptAutomatic: .bool(preemptsAutomatically)
    case .automationUsageMovesPerDay: .int(usageMovesPerDay)
    case .automationAllowedVersions: .strings(allowedVersions.stored)
    case .automationCodexWritesEnabled: .bool(codexWritesEnabled)
    case .automationCodexLimitContinue: .bool(codexLimitContinue)
    default: preconditionFailure("\(key.rawValue) is not an automation setting")
    }
  }
}
