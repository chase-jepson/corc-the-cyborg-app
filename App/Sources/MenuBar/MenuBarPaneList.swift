import Foundation
import Observation
import SessionPaneCore

/// The panes the menu bar icon reads: written by `WaitingAlertMonitor.poll()` (its existing one-second poll — no
/// timer of its own) and read by the icon's label and menu. It stores a new list only when the list changed, so an
/// idle app wakes nothing.
@MainActor
@Observable
final class MenuBarPaneList {
  private(set) var panes: [MenuBarPane] = []

  func update(_ next: [MenuBarPane]) {
    guard next != panes else { return }
    panes = next
  }
}
