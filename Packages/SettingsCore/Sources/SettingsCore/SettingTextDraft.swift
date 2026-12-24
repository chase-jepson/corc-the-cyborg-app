/// The free-text settings.
public enum SettingTextField: CaseIterable, Sendable {
  case shellProgram
  case claudeModel
  case codexModel
}

/// A Settings text field being edited (S1). The typed text is only a draft: it is checked as it is
/// typed, but it reaches the store only through `SettingsStore.commit` — on Return, when the field
/// loses focus, or when the window closes — and only when valid. A refused draft leaves the saved
/// value in use, and `refusal(inUse:)` says so. So clearing a field never saves a leftover prefix.
///
/// A draft remembers the saved value it started from (`baseline`), and committing one nobody edited
/// does nothing. So a draft left in a hidden Settings tab never writes its old value back over a
/// reset or a newer value (F1).
public struct SettingTextDraft: Equatable, Sendable {
  public let field: SettingTextField
  /// The saved value when the draft was taken.
  public let baseline: String
  public var text: String

  /// A draft of `field` holding `baseline`, its saved value.
  public init(field: SettingTextField, baseline: String) {
    self.field = field
    self.baseline = baseline
    text = baseline
  }

  /// The text no longer means the value the draft started from.
  public var isEdited: Bool { value != baseline }

  /// What a commit stores: the text without surrounding whitespace, or nil when it is refused.
  public var value: String? {
    switch field {
    case .shellProgram: try? ShellProgramRule.validate(text).get()
    case .claudeModel, .codexModel: try? ModelNameRule.validate(text).get()
    }
  }

  /// Why the draft cannot be saved, and the saved value that stays in use; nil when it can be saved.
  public func refusal(inUse saved: String) -> String? {
    guard let problem else { return nil }
    return "\(problem) Not saved: still using “\(saved)”."
  }

  /// A soft warning about a value that is saved anyway: a Codex name that is not a full slug.
  public var warning: String? {
    guard field == .codexModel, value != nil, !CodexModelName.looksLikeFullSlug(text) else { return nil }
    return CodexModelName.shortNameWarning
  }

  /// R17: a quiet note — a fact, not a warning — when a Codex name is not in Codex's own model list
  /// (`listedNames`, hidden models included; see `CodexModelCatalog.ModelList`). None when that list
  /// could not be read, when the draft is refused, or when the short-name warning already shows. The
  /// name is saved either way.
  public func listNote(listedNames: Set<String>?) -> String? {
    guard field == .codexModel, warning == nil, let name = value, let listedNames, !listedNames.contains(name)
    else { return nil }
    return CodexModelCatalog.notListedNote
  }

  private var problem: String? {
    switch field {
    case .shellProgram:
      if case .failure(let problem) = ShellProgramRule.validate(text) { return problem.message }
    case .claudeModel, .codexModel:
      if case .failure(let problem) = ModelNameRule.validate(text) { return problem.message }
    }
    return nil
  }
}
