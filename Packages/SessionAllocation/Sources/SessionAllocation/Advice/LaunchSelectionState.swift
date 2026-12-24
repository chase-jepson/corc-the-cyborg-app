import Foundation

/// The launch bar's account selection and where it came from (S4.2, A9). Advice sets the account
/// only when the bar opens or the provider changes — never while Chase is looking at it — and never
/// over a hand pick. The pick advice made is labelled "suggested" while the advice still backs it.
/// It follows the provider the bar reports but has no way to set it, and holds no model.
public struct LaunchSelectionState: Sendable, Equatable {
  /// The selected account; nil when the provider has no account on this Mac.
  public private(set) var workspace: Workspace?
  /// The provider `workspace` belongs to — only to tell a new provider change from a repeated report.
  private var provider: Provider
  /// The selection is advice's pick and the advice still backs it.
  private var isSuggested = false
  /// Chase picked the account by hand since the provider last changed.
  private var isHandPicked = false
  /// The New Session controls have opened once (`opened(suggestion:)`).
  private var hasOpened = false

  /// `workspace` is the toolchain's seeded pick for the starting `provider`.
  public init(provider: Provider, workspace: Workspace?) {
    self.provider = provider
    self.workspace = workspace
  }

  /// The account to label "suggested", if any.
  public var suggestedWorkspace: Workspace? {
    isSuggested ? workspace : nil
  }

  /// The bar opened: it appeared, or it switched to launching agents. Takes the suggestion unless
  /// Chase already picked by hand.
  public mutating func barOpened(suggestion: Workspace?) {
    guard !isHandPicked else { return }
    take(suggestion, else: workspace)
  }

  /// The New Session controls opened. Only the first opening may take the suggestion; every later one
  /// keeps the last pick, whatever usage now suggests (owner ruling 2026-09-30).
  public mutating func opened(suggestion: Workspace?) {
    guard !hasOpened else { return }
    hasOpened = true
    barOpened(suggestion: suggestion)
  }

  /// The provider changed to `provider`. `seeded` is the toolchain's pick for it; `suggestion` was
  /// advised with the OLD pick as the personal/work anchor. A hand pick was for the old provider's
  /// account, so it does not carry over. A repeated report of the same change is ignored: it would
  /// anchor on the pick this change already made, and decide again.
  public mutating func providerChanged(to provider: Provider, seeded: Workspace?, suggestion: Workspace?) {
    guard provider != self.provider else { return }
    self.provider = provider
    isHandPicked = false
    take(suggestion, else: seeded)
  }

  /// New usage facts while the bar is open. Never moves the selection; drops the "suggested" label
  /// once the advice no longer backs the pick.
  public mutating func adviceChanged(suggestion: Workspace?) {
    if suggestion != workspace { isSuggested = false }
  }

  /// Chase picked an account by hand. It always wins.
  public mutating func picked(_ workspace: Workspace?) {
    self.workspace = workspace
    isSuggested = false
    isHandPicked = true
  }

  private mutating func take(_ suggestion: Workspace?, else fallback: Workspace?) {
    workspace = suggestion ?? fallback
    isSuggested = suggestion != nil
  }
}
