/// Where Corc's panel is, from three settings and the state of the workspace window (plan §4.7). Pure rules.
public enum CorcPanelPlacement: Equatable, Sendable {
  /// No panel on screen: Show Corc is off, or the window is minimized or closed and floating is off.
  case hidden
  /// A child window in the workspace window's bottom right corner; it moves with the window.
  case docked
  /// Its own window at the last floating spot. `onTop`: level `.floating` (Always on top while floating).
  case floating(onTop: Bool)

  /// What the workspace window is doing. A window that is not on screen for any other reason counts as closed.
  public enum Workspace: Equatable, Sendable {
    case showing
    case minimized
    case closed
  }

  public init(shows: Bool, floatsWhenMinimized: Bool, onTopWhileFloating: Bool, workspace: Workspace) {
    guard shows else {
      self = .hidden
      return
    }
    switch workspace {
    case .showing: self = .docked
    case .minimized, .closed: self = floatsWhenMinimized ? .floating(onTop: onTopWhileFloating) : .hidden
    }
  }

  public var isOnScreen: Bool { self != .hidden }
}

/// What the director is told about visibility (`CorcInput.visible`): paused, about 0 % CPU, when the panel is
/// hidden, covered, or the screen is locked or asleep.
public struct CorcPanelVisibility: Equatable, Sendable {
  public var placement: CorcPanelPlacement
  /// The panel's own `occlusionState` has `.visible`.
  public var isUncovered: Bool
  public var isScreenLocked: Bool
  public var isScreenAsleep: Bool

  public init(placement: CorcPanelPlacement, isUncovered: Bool, isScreenLocked: Bool, isScreenAsleep: Bool) {
    self.placement = placement
    self.isUncovered = isUncovered
    self.isScreenLocked = isScreenLocked
    self.isScreenAsleep = isScreenAsleep
  }

  public var isVisible: Bool { placement.isOnScreen && isUncovered && !isScreenLocked && !isScreenAsleep }
}

/// Motion: stills and blinks only when Animate Corc is off or Reduce Motion is on.
public func corcMotionAllowed(animates: Bool, reduceMotion: Bool) -> Bool {
  animates && !reduceMotion
}
