import CoreGraphics

/// What the panel needs to know of one app window. The App's `CorcWorkspaceWatch` reads it off each `NSWindow`.
public struct CorcWindowFacts: Equatable, Sendable {
  public var identifier: String?
  public var title: String
  /// Any `NSPanel`, Corc's own included: never the workspace window.
  public var isPanel: Bool
  public var isTitled: Bool
  public var canBecomeMain: Bool
  public var size: CGSize
  public var isMiniaturized: Bool
  public var isVisible: Bool

  public init(
    identifier: String?, title: String, isPanel: Bool, isTitled: Bool, canBecomeMain: Bool, size: CGSize,
    isMiniaturized: Bool, isVisible: Bool
  ) {
    self.identifier = identifier
    self.title = title
    self.isPanel = isPanel
    self.isTitled = isTitled
    self.canBecomeMain = canBecomeMain
    self.size = size
    self.isMiniaturized = isMiniaturized
    self.isVisible = isVisible
  }
}

/// Which window is the workspace window, what it is doing, and which window notices count (plan §4.7). SwiftUI
/// owns the window, so the watch finds it by these rules and never changes it.
public enum CorcWorkspaceRules {
  /// Titles of the app's other windows, which the fallback search skips.
  public static let otherTitles = ["Help", "Playbooks", "Settings"]

  /// The index of the workspace window: the first window that is not a panel and whose identifier carries the scene
  /// id; else the largest titled window that can be main and is not a panel, Settings, Help or Playbooks.
  public static func locate(in windows: [CorcWindowFacts], sceneID: String) -> Int? {
    let candidates = windows.indices.filter { !windows[$0].isPanel }
    if let byID = candidates.first(where: { windows[$0].identifier?.localizedCaseInsensitiveContains(sceneID) == true }) {
      return byID
    }
    return candidates
      .filter { index in
        let window = windows[index]
        return window.isTitled && window.canBecomeMain
          && !otherTitles.contains(where: window.title.contains)
          && window.identifier?.localizedCaseInsensitiveContains("settings") != true
      }
      .max { area(windows[$0]) < area(windows[$1]) }
  }

  /// No window, or one that is not on screen for any other reason, is closed (SwiftUI may only order it out).
  public static func state(of window: CorcWindowFacts?) -> CorcPanelPlacement.Workspace {
    guard let window else { return .closed }
    if window.isMiniaturized { return .minimized }
    return window.isVisible ? .showing : .closed
  }

  /// Where a window notice came from.
  public enum Sender: Equatable, Sendable {
    /// The app itself (unhide), or no object.
    case notAWindow
    case corcPanel
    /// The window the watch took for the workspace last time.
    case workspaceWindow
    case otherWindow
  }

  public enum Notice: Equatable, Sendable {
    case ignore
    /// Look again; a will-notice forces this state, since the window has not changed yet.
    case look(forcing: CorcPanelPlacement.Workspace?)
  }

  /// What a notice does. While the app is hidden (⌘H) every window is off screen: that is not a close, so nothing
  /// changes. Corc's own panel never counts. A will-notice (miniaturize, close) forces its state only for the
  /// workspace window itself; any other notice makes the watch look again.
  public static func notice(
    from sender: Sender, forcing forced: CorcPanelPlacement.Workspace?, appIsHidden: Bool
  ) -> Notice {
    guard !appIsHidden else { return .ignore }
    switch sender {
    case .corcPanel: return .ignore
    case .otherWindow where forced != nil: return .ignore
    case .notAWindow, .workspaceWindow, .otherWindow: return .look(forcing: forced)
    }
  }

  private static func area(_ window: CorcWindowFacts) -> CGFloat { window.size.width * window.size.height }
}
