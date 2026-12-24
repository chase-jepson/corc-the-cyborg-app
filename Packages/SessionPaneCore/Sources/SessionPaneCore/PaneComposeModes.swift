import Foundation
import Observation

/// Which panes' Option key composes characters (Option is not Meta), for the cell headers'
/// `⌥ Compose` chip. The truth is each pane's own terminal view: SwiftTerm flips its
/// `optionAsMetaKey` inside its `keyDown` on ⌥⌘O and tells no one. So this map is never a second
/// flag — it re-reads the view one run-loop turn after every key-down to it (A2).
///
/// Whatever the key: SwiftTerm matches "o" in the layout-dependent `charactersIgnoringModifiers`, and
/// it has a second toggle in its kitty keyboard path, so matching ⌥⌘O here would miss a switch.
/// Writes happen only on a change, and never while SwiftUI updates a view: a pane's view is made in
/// `updateNSView`, so a new pane is recorded on the next turn too.
@MainActor
@Observable
public final class PaneComposeModes {
  /// The panes whose Option key composes. The one observed value.
  private var composing: Set<UUID> = []
  /// Panes with a live view (appeared, not forgotten): a re-read still pending when a pane closes
  /// must not bring it back.
  @ObservationIgnored private var tracked: Set<UUID> = []
  @ObservationIgnored private let nextTurn: (@escaping @MainActor @Sendable () -> Void) -> Void

  /// `nextTurn` runs work once the current event is handled; tests pass their own.
  public init(
    nextTurn: @escaping (@escaping @MainActor @Sendable () -> Void) -> Void = PaneComposeModes.mainQueueNextTurn
  ) {
    self.nextTurn = nextTurn
  }

  public nonisolated static func mainQueueNextTurn(_ work: @escaping @MainActor @Sendable () -> Void) {
    DispatchQueue.main.async { work() }
  }

  public func isComposing(_ id: UUID) -> Bool {
    composing.contains(id)
  }

  /// Pane `id`'s view was just made (inside a view update). `isMeta` reads the view's live value;
  /// nil once the view is gone.
  public func paneAppeared(_ id: UUID, isMeta: @escaping @MainActor @Sendable () -> Bool?) {
    tracked.insert(id)
    reRead(id, isMeta: isMeta)
  }

  /// A key-down is about to reach pane `id`'s view. Any key: the view may switch while it handles it.
  public func keyDownWillReach(_ id: UUID, isMeta: @escaping @MainActor @Sendable () -> Bool?) {
    reRead(id, isMeta: isMeta)
  }

  /// The pane closed: drop it, and any re-read still on its way.
  public func forget(_ id: UUID) {
    tracked.remove(id)
    if composing.contains(id) { composing.remove(id) }
  }

  private func reRead(_ id: UUID, isMeta: @escaping @MainActor @Sendable () -> Bool?) {
    nextTurn { [weak self] in
      guard let self, tracked.contains(id), let isMeta = isMeta() else { return }
      record(id, isComposing: !isMeta)
    }
  }

  private func record(_ id: UUID, isComposing: Bool) {
    guard isComposing != composing.contains(id) else { return }
    if isComposing {
      composing.insert(id)
    } else {
      composing.remove(id)
    }
  }
}
