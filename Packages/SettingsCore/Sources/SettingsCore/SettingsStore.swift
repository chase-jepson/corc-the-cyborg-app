import Foundation
import Observation
import SessionAllocation
import ThemeCore

/// The one writer of the `commandos.settings.*` keys (A4). Views bind to its properties and redraw
/// through Observation — each property on its own, so a view reading one setting never redraws when
/// another changes (a terminal cell must not resize over an editor change, A7). App-lifetime consumers
/// that are not views (the waiting-alert monitor, the terminal view store) register `onChange`
/// callbacks. A write stores the value only when it changes, with every clamp and rule applied first;
/// an invalid name is refused and the last good one kept.
@MainActor
public final class SettingsStore: Observable {
  /// Exactly what `reset()` removes (A5): the v1 keys, never recents, `commandos.usage.*`, the
  /// notice dismissal, AppKit window state, saved agent sessions, Own copies or anything on disk.
  public nonisolated static let resetScope = SettingKey.allCases.map(\.rawValue)

  private let defaults: UserDefaults
  private let registrar = ObservationRegistrar()
  private var callbacks: [(keys: Set<SettingKey>, perform: (SettingChange) -> Void)] = []
  private var values: SettingsValues

  public init(defaults: UserDefaults) {
    self.defaults = defaults
    values = SettingsValues(reading: { Self.storedObject($0, in: defaults) })
  }

  // MARK: General

  public var launchKind: LaunchKind {
    get { read(\.launchKind).launchKind }
    set { update { $0.launchKind = newValue } }
  }

  public var shellProgram: String { read(\.shellProgram).shellProgram }

  /// Stores the trimmed name, or returns why it cannot be used (and keeps the current one).
  @discardableResult
  public func setShellProgram(_ raw: String) -> ShellProgramProblem? {
    switch ShellProgramRule.validate(raw) {
    case .failure(let problem):
      return problem
    case .success(let name):
      update { $0.shellProgram = name }
      return nil
    }
  }

  /// The app theme: Corc (default), System or a UseAI theme. Unknown stored values read as Corc.
  public var appTheme: ThemeID {
    get { read(\.appTheme).appTheme }
    set { update { $0.appTheme = newValue } }
  }

  /// "Show Corc in the menu bar" (#85): the menu bar icon.
  public var showsMenuBarIcon: Bool {
    get { read(\.showsMenuBarIcon).showsMenuBarIcon }
    set { update { $0.showsMenuBarIcon = newValue } }
  }

  // MARK: Agents

  public var defaultProvider: Provider {
    get { read(\.defaultProvider).defaultProvider }
    set { update { $0.defaultProvider = newValue } }
  }

  public var claudeModel: String { read(\.claudeModel).claudeModel }
  public var codexModel: String { read(\.codexModel).codexModel }

  /// The model a launch picker starts on for `provider`.
  public func model(for provider: Provider) -> String {
    switch provider {
    case .claude: claudeModel
    case .codex: codexModel
    }
  }

  /// Stores the trimmed name, or returns why it cannot be used (and keeps the current one).
  @discardableResult
  public func setModel(_ raw: String, for provider: Provider) -> ModelNameProblem? {
    switch ModelNameRule.validate(raw) {
    case .failure(let problem):
      return problem
    case .success(let name):
      update {
        switch provider {
        case .claude: $0.claudeModel = name
        case .codex: $0.codexModel = name
        }
      }
      return nil
    }
  }

  // MARK: Text fields (S1) and launch defaults (N2)

  /// A draft of `field` holding its saved value, for a Settings text field to edit.
  public func draft(for field: SettingTextField) -> SettingTextDraft {
    SettingTextDraft(field: field, baseline: value(of: field))
  }

  /// The saved value of `field`.
  public func value(of field: SettingTextField) -> String {
    switch field {
    case .shellProgram: shellProgram
    case .claudeModel: claudeModel
    case .codexModel: codexModel
    }
  }

  /// Stores `draft` if it is valid and edited. Returns false only for a refused draft, which changes
  /// nothing, so the saved value stays in use. An unedited draft changes nothing either: it may be
  /// older than the saved value (F1).
  @discardableResult
  public func commit(_ draft: SettingTextDraft) -> Bool {
    guard let value = draft.value else { return false }
    guard draft.isEdited else { return true }
    switch draft.field {
    case .shellProgram: update { $0.shellProgram = value }
    case .claudeModel: update { $0.claudeModel = value }
    case .codexModel: update { $0.codexModel = value }
    }
    return true
  }

  /// What a new launch form or sheet starts on — read WITHOUT observation. A launch picker takes these
  /// once as its initial state, so the view that builds it (inside the workspace split) must not
  /// redraw when a default changes, or on each keystroke in Settings.
  public var launchDefaults: LaunchDefaults { LaunchDefaults(values) }

  // MARK: Terminal (SH2 wires these)

  public var terminalFont: TerminalFontSetting {
    get { read(\.terminalFont).terminalFont }
    set { update { $0.terminalFont = newValue } }
  }

  /// Points, clamped to `SettingDefaults.fontSizeRange`.
  public var terminalFontSize: Int {
    get { read(\.terminalFontSize).terminalFontSize }
    set { update { $0.terminalFontSize = newValue } }
  }

  /// Lines, clamped to `SettingDefaults.scrollbackLinesRange`.
  public var terminalScrollbackLines: Int {
    get { read(\.terminalScrollbackLines).terminalScrollbackLines }
    set { update { $0.terminalScrollbackLines = newValue } }
  }

  public var terminalOptionKey: OptionKeySetting {
    get { read(\.terminalOptionKey).terminalOptionKey }
    set { update { $0.terminalOptionKey = newValue } }
  }

  // MARK: Editor (SH3 wires these)

  /// Points, clamped to `SettingDefaults.fontSizeRange`.
  public var editorFontSize: Int {
    get { read(\.editorFontSize).editorFontSize }
    set { update { $0.editorFontSize = newValue } }
  }

  /// Automatic is the system monospaced font. A name that is not installed draws as Automatic.
  public var editorFont: EditorFontSetting {
    get { read(\.editorFont).editorFont }
    set { update { $0.editorFont = newValue } }
  }

  /// Spaces per indent level and the width of a Tab, clamped to `SettingDefaults.tabSizeRange`.
  public var editorTabSize: Int {
    get { read(\.editorTabSize).editorTabSize }
    set { update { $0.editorTabSize = newValue } }
  }

  /// Tab and new indents insert spaces (on) or a tab character (off).
  public var editorInsertSpaces: Bool {
    get { read(\.editorInsertSpaces).editorInsertSpaces }
    set { update { $0.editorInsertSpaces = newValue } }
  }

  /// An opened file keeps the indentation it already uses (spaces or tabs, and the width); the two
  /// settings above apply when the file shows none.
  public var editorDetectIndentation: Bool {
    get { read(\.editorDetectIndentation).editorDetectIndentation }
    set { update { $0.editorDetectIndentation = newValue } }
  }

  public var editorTheme: EditorThemeSetting {
    get { read(\.editorTheme).editorTheme }
    set { update { $0.editorTheme = newValue } }
  }

  public var editorWrapsLines: Bool {
    get { read(\.editorWrapsLines).editorWrapsLines }
    set { update { $0.editorWrapsLines = newValue } }
  }

  public var editorShowsLineNumbers: Bool {
    get { read(\.editorShowsLineNumbers).editorShowsLineNumbers }
    set { update { $0.editorShowsLineNumbers = newValue } }
  }

  /// An opted-in, delayed save of a dirty editor buffer. Off in a new install.
  public var editorAutoSave: Bool {
    get { read(\.editorAutoSave).editorAutoSave }
    set { update { $0.editorAutoSave = newValue } }
  }

  /// Additional exact names hidden in Files and project content search.
  public var filesHiddenNames: [String] {
    get { read(\.filesHiddenNames).filesHiddenNames }
    set { update { $0.filesHiddenNames = newValue } }
  }

  // MARK: Notifications

  /// "Notify when an agent is waiting".
  public var waitingAlertsEnabled: Bool {
    get { read(\.waitingAlertsEnabled).waitingAlertsEnabled }
    set { update { $0.waitingAlertsEnabled = newValue } }
  }

  // MARK: Automation (core-three plan §4–§7)

  /// Settings ▸ Automation, as one value: a write stores each field that changed, clamped
  /// (`AutomationSettings.normalized`), except the Codex write flag — the store keeps its own, which only
  /// `typesIntoCodexSessions` changes (A20, CX7). Read without observation off the main actor through a snapshot
  /// the app keeps (`onChange(of: SettingKey.automation)`).
  public var automation: AutomationSettings {
    get { read(\.automation).automation }
    set { update { $0.automation = newValue.keepingCodexWrites(of: $0.automation) } }
  }

  /// Settings ▸ Automation's "Type into Codex sessions" (CX7), the flag's one writer. Off until the owner clicks it: the
  /// live kill switch, since `PaneInjector` reads the gate at every check. A running pane launched with it off stays
  /// reads-only until a Relaunch (`AgentAutomationUse`, A14).
  public var typesIntoCodexSessions: Bool {
    get { read(\.automation).automation.codexWritesEnabled }
    set { update { $0.automation.storedCodexWritesEnabled = newValue } }
  }

  /// The "Also rotate past" field's draft, from the saved cap.
  public func tokenCapDraft() -> TokenCapDraft {
    TokenCapDraft(baseline: automation.rotationTokenCap)
  }

  /// Stores `draft` if it is valid and edited. Returns false only for a refused draft, which changes
  /// nothing, so the saved cap stays in use. An unedited draft changes nothing either.
  @discardableResult
  public func commit(_ draft: TokenCapDraft) -> Bool {
    guard case .success(let cap) = draft.result else { return false }
    guard draft.isEdited else { return true }
    update { $0.automation.rotationTokenCap = cap }
    return true
  }

  // MARK: Corc (step 6 plan §4.8)

  /// Show Corc. Off hides the avatar; the banners and notifications stay.
  public var showsCorc: Bool {
    get { read(\.showsCorc).corc.shows }
    set { update { $0.corc.shows = newValue } }
  }

  /// Float when the main window is minimized (or closed).
  public var corcFloatsWhenMinimized: Bool {
    get { read(\.corcFloatsWhenMinimized).corc.floatsWhenMinimized }
    set { update { $0.corc.floatsWhenMinimized = newValue } }
  }

  /// Always on top while floating.
  public var corcStaysOnTopWhileFloating: Bool {
    get { read(\.corcStaysOnTopWhileFloating).corc.staysOnTopWhileFloating }
    set { update { $0.corc.staysOnTopWhileFloating = newValue } }
  }

  /// Show asks in Corc's bubble.
  public var corcShowsAsksInBubble: Bool {
    get { read(\.corcShowsAsksInBubble).corc.showsAsksInBubble }
    set { update { $0.corc.showsAsksInBubble = newValue } }
  }

  /// Corc's sounds. Off by default.
  public var corcSoundsEnabled: Bool {
    get { read(\.corcSoundsEnabled).corc.soundsEnabled }
    set { update { $0.corc.soundsEnabled = newValue } }
  }

  /// Animate Corc. Off gives stills and blinks only.
  public var corcAnimates: Bool {
    get { read(\.corcAnimates).corc.animates }
    set { update { $0.corc.animates = newValue } }
  }

  public var corcSize: CorcSize {
    get { read(\.corcSize).corc.size }
    set { update { $0.corc.size = newValue } }
  }

  // MARK: Reset and change callbacks

  /// Removes every key in `resetScope` — one by one, never the whole domain — and brings back the
  /// defaults, calling back for each key whose value changed so live effects re-apply.
  public func reset() {
    for key in Self.resetScope {
      defaults.removeObject(forKey: key)
    }
    apply(SettingsValues.standard, isReset: true)
  }

  /// Runs `perform` after a write or reset changes one of `keys`, once per changed key. For consumers
  /// that live as long as the app; views observe the properties instead.
  public func onChange(of keys: Set<SettingKey>, perform: @escaping (SettingChange) -> Void) {
    callbacks.append((keys: keys, perform: perform))
  }

  // MARK: Storage

  /// What `defaults` holds for `key`. The Codex write flag counts only as stored: one in the launch
  /// arguments (`-commandos.settings.automation.typeIntoCodexSessions '<true/>'`, which `.standard` reads in
  /// Release too) or in the registered defaults reads as missing, so off (A20, review-hard L1).
  private static func storedObject(_ key: SettingKey, in defaults: UserDefaults) -> Any? {
    let volatileDomains = [UserDefaults.argumentDomain, UserDefaults.registrationDomain]
    if key == .automationCodexWritesEnabled,
      volatileDomains.contains(where: { defaults.volatileDomain(forName: $0)[key.rawValue] != nil })
    {
      return nil
    }
    if key == .automationCodexLimitContinue,
      volatileDomains.contains(where: { defaults.volatileDomain(forName: $0)[key.rawValue] != nil })
    {
      return nil
    }
    return defaults.object(forKey: key.rawValue)
  }

  /// Registers the read of the one property `keyPath` names, then hands back the values.
  private func read<Member>(_ keyPath: KeyPath<SettingsStore, Member>) -> SettingsValues {
    registrar.access(self, keyPath: keyPath)
    return values
  }

  private func update(_ change: (inout SettingsValues) -> Void) {
    var next = values
    change(&next)
    let normalized = next.normalized()
    for key in values.changedKeys(to: normalized) {
      defaults.set(normalized.stored(key).object, forKey: key.rawValue)
    }
    apply(normalized, isReset: false)
  }

  /// Makes `next` current, telling the observers and callbacks of exactly the keys that changed.
  private func apply(_ next: SettingsValues, isReset: Bool) {
    let changed = values.changedKeys(to: next)
    guard !changed.isEmpty else { return }
    for key in changed { mark(key, .willSet) }
    values = next
    for key in changed { mark(key, .didSet) }
    for key in changed {
      for callback in callbacks where callback.keys.contains(key) {
        callback.perform(SettingChange(key: key, isReset: isReset))
      }
    }
  }

  private enum MutationPhase {
    case willSet
    case didSet
  }

  /// The observable property each key is read through.
  private func mark(_ key: SettingKey, _ phase: MutationPhase) {
    switch key {
    case .launchKind: mark(\.launchKind, phase)
    case .shellProgram: mark(\.shellProgram, phase)
    case .appTheme: mark(\.appTheme, phase)
    case .defaultProvider: mark(\.defaultProvider, phase)
    case .claudeModel: mark(\.claudeModel, phase)
    case .codexModel: mark(\.codexModel, phase)
    case .terminalFontFamily: mark(\.terminalFont, phase)
    case .terminalFontSize: mark(\.terminalFontSize, phase)
    case .terminalScrollbackLines: mark(\.terminalScrollbackLines, phase)
    case .terminalOptionKey: mark(\.terminalOptionKey, phase)
    case .editorFontSize: mark(\.editorFontSize, phase)
    case .editorFontFamily: mark(\.editorFont, phase)
    case .editorTabSize: mark(\.editorTabSize, phase)
    case .editorInsertSpaces: mark(\.editorInsertSpaces, phase)
    case .editorDetectIndentation: mark(\.editorDetectIndentation, phase)
    case .editorTheme: mark(\.editorTheme, phase)
    case .editorWrapLines: mark(\.editorWrapsLines, phase)
    case .editorLineNumbers: mark(\.editorShowsLineNumbers, phase)
    case .editorAutoSave: mark(\.editorAutoSave, phase)
    case .filesHiddenNames: mark(\.filesHiddenNames, phase)
    case .waitingAlerts: mark(\.waitingAlertsEnabled, phase)
    case .showMenuBarIcon: mark(\.showsMenuBarIcon, phase)
    case .automationRotation, .automationRotationPendingPercent, .automationRotationForcePercent,
      .automationRotationTokenCap, .automationRotationNoticeMinutes, .automationRotationBudgetTurns,
      .automationRotationBudgetWorkingMinutes, .automationClaudeStatusLine, .automationMessages,
      .automationLimitPolicy, .automationPreemptPercent, .automationPreemptAutomatic, .automationUsageMovesPerDay,
      .automationAllowedVersions, .automationCodexWritesEnabled:
      mark(\.automation, phase)
    case .automationCodexLimitContinue:
      mark(\.automation, phase)
    case .corcShow: mark(\.showsCorc, phase)
    case .corcFloatWhenMinimized: mark(\.corcFloatsWhenMinimized, phase)
    case .corcAlwaysOnTopWhileFloating: mark(\.corcStaysOnTopWhileFloating, phase)
    case .corcShowAsksInBubble: mark(\.corcShowsAsksInBubble, phase)
    case .corcSounds: mark(\.corcSoundsEnabled, phase)
    case .corcAnimate: mark(\.corcAnimates, phase)
    case .corcSize: mark(\.corcSize, phase)
    }
  }

  private func mark<Member>(_ keyPath: KeyPath<SettingsStore, Member>, _ phase: MutationPhase) {
    switch phase {
    case .willSet: registrar.willSet(self, keyPath: keyPath)
    case .didSet: registrar.didSet(self, keyPath: keyPath)
    }
  }
}
