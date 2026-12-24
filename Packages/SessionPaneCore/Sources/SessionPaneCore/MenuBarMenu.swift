import Foundation

/// One pane as the menu bar icon sees it: its title as the grid shows it, its kind, and whether the grid
/// draws it as Waiting (the orange state, `PaneStatus.waiting`). Claude and Codex agents are both `.agent`:
/// the menu treats them alike.
public struct MenuBarPane: Sendable, Equatable {
  public let id: UUID
  public let title: String
  public let kind: SessionPaneMetadata.Kind
  public let isWaiting: Bool

  public init(id: UUID, title: String, kind: SessionPaneMetadata.Kind, isWaiting: Bool) {
    self.id = id
    self.title = title
    self.kind = kind
    self.isWaiting = isWaiting
  }
}

/// A row of the menu bar icon's menu, in draw order.
public enum MenuBarMenuItem: Sendable, Equatable {
  /// A session waiting on you; a click brings its pane forward.
  case waitingPane(id: UUID, title: String)
  case separator
  /// "Show Corc" or "Hide Corc": the floating avatar.
  case toggleCorc(title: String)
  /// The main window.
  case openCorc
  case settings
  case quit

  public var title: String? {
    switch self {
    case .waitingPane(_, let title), .toggleCorc(let title): title
    case .separator: nil
    case .openCorc: MenuBarMenu.openCorcTitle
    case .settings: MenuBarMenu.settingsTitle
    case .quit: MenuBarMenu.quitTitle
    }
  }
}

/// The menu bar icon (#85): what its menu lists, and which Corc asset it shows. Pure — the app only draws it.
public enum MenuBarMenu {
  public static let showCorcTitle = "Show Corc"
  public static let hideCorcTitle = "Hide Corc"
  public static let openCorcTitle = "Open Corc"
  public static let settingsTitle = "Settings…"
  public static let quitTitle = "Quit Corc"

  /// Colored head on either menu bar appearance; the light and dark slots keep the same legible art.
  public static let plainAssetName = "CorcMenuBar"
  public static let waitingAssetName = "CorcMenuBarWaiting"

  /// The panes that count as waiting: an agent the grid shows as Waiting. A shell is never Waiting
  /// (owner ruling 2026-09-27), whatever its flag says.
  public static func waitingPanes(_ panes: [MenuBarPane]) -> [MenuBarPane] {
    panes.filter { $0.isWaiting && $0.kind == .agent }
  }

  public static func assetName(for panes: [MenuBarPane]) -> String {
    waitingPanes(panes).isEmpty ? plainAssetName : waitingAssetName
  }

  /// The waiting sessions (none: no such section), then Show or Hide Corc, Open Corc, Settings…, Quit Corc.
  public static func items(panes: [MenuBarPane], isCorcShown: Bool) -> [MenuBarMenuItem] {
    let waiting = waitingPanes(panes).map { MenuBarMenuItem.waitingPane(id: $0.id, title: $0.title) }
    let lead: [MenuBarMenuItem] = waiting.isEmpty ? [] : waiting + [.separator]
    return lead + [
      .toggleCorc(title: isCorcShown ? hideCorcTitle : showCorcTitle), .openCorc, .separator, .settings, .quit,
    ]
  }
}
