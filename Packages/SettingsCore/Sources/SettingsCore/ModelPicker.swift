/// What a Settings ▸ Agents model picker selects: one of its presets, or Custom (free text).
public enum ModelChoice: Hashable, Sendable {
  case preset(String)
  case custom
}

/// A model picker in Settings ▸ Agents: its presets, or Custom with a free-text field (A11 for Claude,
/// PP7 for Codex — one rule for both). It follows the store: the saved name selects its preset, and any
/// other name shows as Custom. Custom stays chosen — even when the field holds a preset's name — until a
/// preset is picked or the picker is refilled from the store, so the field never vanishes while it is
/// being edited. A new list is a refill against it, except that a Custom pick stays.
public struct ModelPicker: Equatable, Sendable {
  /// The names offered, in menu order.
  public private(set) var presets: [String]
  /// Custom was picked; cleared by a preset pick or a refill from the store, never by a new list
  /// (review-pp7 L1).
  private var isCustomPicked = false
  /// The saved name was not a preset at the last refill or new list, so the field opened for it.
  /// Kept apart from a pick, so a new list that has the name selects it (review-lows LOW-3).
  private var isSavedNameCustom = false

  public init(presets: [String]) {
    self.presets = presets
  }

  /// What the picker shows for the saved name.
  public func choice(saved: String) -> ModelChoice {
    isCustomPicked || isSavedNameCustom || !presets.contains(saved) ? .custom : .preset(saved)
  }

  /// Picks `choice`. Returns the preset to save at once; nil for Custom, which only opens the field and
  /// saves nothing until the field is committed.
  public mutating func choose(_ choice: ModelChoice) -> String? {
    switch choice {
    case .preset(let name):
      guard presets.contains(name) else { return nil }
      isCustomPicked = false
      isSavedNameCustom = false
      return name
    case .custom:
      isCustomPicked = true
      return nil
    }
  }

  /// Back to what the store says: the saved name's preset, or Custom when it is not one.
  public mutating func refill(saved: String) {
    isCustomPicked = false
    isSavedNameCustom = !presets.contains(saved)
  }

  /// `newPresets` as the list, with the store unchanged (the account's models, read as the tab opens): a
  /// refill against it — the saved name selects its preset, or shows as Custom when the list lacks it —
  /// except that a Custom pick made before the list came stays (review-pp7 L1).
  public mutating func replacePresets(_ newPresets: [String], saved: String) {
    presets = newPresets
    isSavedNameCustom = !presets.contains(saved)
  }
}

extension ModelPicker {
  /// Settings ▸ Agents' Claude picker (A11): haiku, sonnet, opus — a saved name selects one only when it
  /// is exactly that alias — or Custom.
  public static var claude: ModelPicker {
    ModelPicker(presets: ClaudeModelPreset.allCases.map(\.rawValue))
  }
}
