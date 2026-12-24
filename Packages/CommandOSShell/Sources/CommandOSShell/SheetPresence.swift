import Observation

/// A notice that a window's sheets may have changed.
public enum SheetNotice: Sendable {
  /// AppKit's `willBeginSheet`.
  case began
  /// AppKit's `didEndSheet`.
  case ended
  /// The window became key again — which it does when its sheet closes, even if the end notice is lost.
  case windowBecameKey
}

/// Whether a window has a sheet up. While one is up, the menu commands that switch the project or open
/// another sheet stay off: a project switch drops the sheet mid-task (the Worktrees sheet mid-removal
/// loses its result and skips its `interactiveDismissDisabled`).
///
/// It never counts notices: after every notice it reads the window itself (`isSheetAttached`) on the
/// next run-loop turn, when AppKit has finished attaching or detaching the sheet. So one missed notice
/// cannot leave the menus off for good — the next notice heals it (review LOW 1, 2026-09-30).
@MainActor
@Observable
public final class SheetPresence {
  public private(set) var isSheetUp: Bool

  @ObservationIgnored private let isSheetAttached: @MainActor () -> Bool
  @ObservationIgnored private let nextTurn: @MainActor (@escaping @MainActor () -> Void) -> Void
  @ObservationIgnored private var isReadScheduled = false

  /// `isSheetAttached` reads the window (`attachedSheet != nil`); `nextTurn` runs work on the next
  /// run-loop turn.
  public init(
    isSheetAttached: @escaping @MainActor () -> Bool,
    nextTurn: @escaping @MainActor (@escaping @MainActor () -> Void) -> Void
  ) {
    self.isSheetAttached = isSheetAttached
    self.nextTurn = nextTurn
    isSheetUp = isSheetAttached()
  }

  /// A sheet is about to show: the menus turn off at once. Every notice reads the window again on the
  /// next turn, and the window's answer wins.
  public func noticed(_ notice: SheetNotice) {
    if notice == .began {
      isSheetUp = true
    }
    guard !isReadScheduled else { return }
    isReadScheduled = true
    nextTurn { [weak self] in
      guard let self else { return }
      isReadScheduled = false
      isSheetUp = isSheetAttached()
    }
  }
}
