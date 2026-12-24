import Foundation

/// What a Claude session runs with now, as its own lines say (Chase's Q119, 2026-10-12: a rotation's fresh session
/// keeps the model and the permission mode). The model comes from the status line (`model.id`): the first one
/// this generation reported, and the newest, so a `/model` change shows. The permission mode is the newest one a
/// main-chain hook named (`permission_mode`). Each is nil until a line says it.
public struct ClaudeSessionSettings: Sendable, Equatable {
  public private(set) var firstModelID: String?
  public private(set) var modelID: String?
  public private(set) var permissionMode: String?

  public init(firstModelID: String? = nil, modelID: String? = nil, permissionMode: String? = nil) {
    self.firstModelID = firstModelID
    self.modelID = modelID
    self.permissionMode = permissionMode
  }

  /// The model the session runs now when it is not the one it started on — a `/model` change; nil when it is the
  /// same, or no status line said.
  public var changedModelID: String? {
    guard let modelID, let firstModelID, modelID != firstModelID else { return nil }
    return modelID
  }

  /// A status line's model: the first one stays as the one this generation started on.
  func noting(modelID model: String?) -> ClaudeSessionSettings {
    guard let model, !model.isEmpty else { return self }
    var next = self
    if next.firstModelID == nil { next.firstModelID = model }
    next.modelID = model
    return next
  }

  /// A main-chain hook's permission mode; a hook that names none changes nothing.
  func noting(permissionMode mode: String?) -> ClaudeSessionSettings {
    guard let mode, !mode.isEmpty else { return self }
    var next = self
    next.permissionMode = mode
    return next
  }
}
