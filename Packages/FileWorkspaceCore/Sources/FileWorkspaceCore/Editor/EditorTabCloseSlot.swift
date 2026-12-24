/// What the slot at the end of an editor tab shows (S7, the Orca and VS Code pattern): the close
/// button while the pointer is over the tab; else the unsaved-changes dot; else the close button on
/// the active tab; else nothing. The tab keeps the slot's width in every case, so its name never
/// shifts under the pointer. This is the one place the rule lives.
public enum EditorTabCloseSlot: Sendable, Equatable {
  case closeButton
  case unsavedDot
  case empty

  public static func showing(isHovered: Bool, isActive: Bool, isDirty: Bool) -> EditorTabCloseSlot {
    if isHovered { return .closeButton }
    if isDirty { return .unsavedDot }
    return isActive ? .closeButton : .empty
  }

  /// A hidden close button takes no click, keyboard focus or VoiceOver stop.
  public var showsCloseButton: Bool { self == .closeButton }
  public var showsUnsavedDot: Bool { self == .unsavedDot }
}
