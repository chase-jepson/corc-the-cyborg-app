import Foundation

/// The Sessions grid's one-line banner for a per-cell action (e.g. "Relaunch failed: …", or a
/// relaunch's non-blocking warning). It belongs to the pane it is about, so it never outlives it:
/// it clears when that pane leaves the grid, on the next successful launch or relaunch, or when the
/// user dismisses it.
public struct PaneActionBanner: Sendable, Equatable {
  public private(set) var message: String?
  /// The pane the message is about; `nil` when it is about no one pane.
  public private(set) var paneID: UUID?

  public init() {}

  /// Show `message` about `paneID`; a `nil` message clears the banner.
  public mutating func show(_ message: String?, about paneID: UUID?) {
    self.message = message
    self.paneID = message == nil ? nil : paneID
  }

  /// The user closed it, or a launch or relaunch worked (the old message no longer describes the grid).
  public mutating func dismiss() {
    message = nil
    paneID = nil
  }

  /// Folds in the live pane list: a message about a pane that is gone goes with it.
  public mutating func reconcile(liveIDs: [UUID]) {
    guard let paneID, !liveIDs.contains(paneID) else { return }
    dismiss()
  }
}
