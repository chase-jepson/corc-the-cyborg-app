import AppKit
import CorcAvatarHost
import OSLog

/// Finds the workspace window and tells the panel when it is shown, minimized, closed, moved or resized (plan §4.7).
/// It reads the window; it never changes one.
///
/// SwiftUI owns the window, so the watch finds it. The decisions are `CorcWorkspaceRules` (CorcAvatarCore, tested
/// there): which window is the workspace window, its state, and which notices count. This file reads the windows
/// into `CorcWindowFacts` and follows the rules.
@MainActor
final class CorcWorkspaceWatch {
  /// The scene id of `CommandOSApp`'s workspace window (`CommandOSApp.workspaceWindowID`).
  static let sceneID = "workspace"
  private static let log = Logger(subsystem: "dev.commandos.app", category: "corc-panel")

  private(set) var state = CorcPanelPlacement.Workspace.closed
  private(set) weak var window: NSWindow?

  private var onChange: (@MainActor () -> Void)?
  private var observers: [NSObjectProtocol] = []
  private var lastLogged: String?

  init(onChange: @escaping @MainActor () -> Void) {
    self.onChange = onChange
    let windowCenter = NotificationCenter.default
    let windowNames: [(NSNotification.Name, CorcPanelPlacement.Workspace?)] = [
      (NSWindow.willMiniaturizeNotification, .minimized),
      (NSWindow.didMiniaturizeNotification, .minimized),
      (NSWindow.didDeminiaturizeNotification, nil),
      (NSWindow.willCloseNotification, .closed),
      (NSWindow.didBecomeKeyNotification, nil),
      (NSWindow.didBecomeMainNotification, nil),
      (NSWindow.didResizeNotification, nil),
      (NSWindow.didMoveNotification, nil),
      (NSWindow.didExitFullScreenNotification, nil),
      (NSApplication.didUnhideNotification, nil),
    ]
    observers = windowNames.map { name, forced in
      windowCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
        // The notice is delivered on the main queue; it is not Sendable, so it crosses the isolation unchecked.
        nonisolated(unsafe) let notice = note
        MainActor.assumeIsolated { self?.noticed(notice, forced: forced) }
      }
    }
  }

  func stop() {
    observers.forEach(NotificationCenter.default.removeObserver)
    observers = []
    onChange = nil
  }

  /// Looks again. The panel calls it at start and before it acts on `state`.
  func refresh() {
    update(forced: nil)
  }

  private func noticed(_ note: Notification, forced: CorcPanelPlacement.Workspace?) {
    let sender: CorcWorkspaceRules.Sender
    switch note.object {
    case is CorcPanelWindow: sender = .corcPanel
    case let object as NSWindow: sender = object === window ? .workspaceWindow : .otherWindow
    default: sender = .notAWindow
    }
    guard case .look(let state) = CorcWorkspaceRules.notice(from: sender, forcing: forced, appIsHidden: NSApp.isHidden) else {
      return
    }
    update(forced: state)
  }

  private func update(forced: CorcPanelPlacement.Workspace?) {
    let found = locate()
    let new = forced ?? CorcWorkspaceRules.state(of: found.map { Self.facts($0) })
    window = found
    state = new
    #if DEBUG
    describe(found, state: new)
    #endif
    // Always: a move or a resize changes the docked frame while the state stays the same. The panel's refresh
    // is idempotent.
    onChange?()
  }

  /// The window the rules pick for the workspace.
  private func locate() -> NSWindow? {
    let windows = NSApp.windows
    return CorcWorkspaceRules.locate(in: windows.map { Self.facts($0) }, sceneID: Self.sceneID).map { windows[$0] }
  }

  private static func facts(_ window: NSWindow) -> CorcWindowFacts {
    CorcWindowFacts(
      identifier: window.identifier?.rawValue, title: window.title, isPanel: window is NSPanel,
      isTitled: window.styleMask.contains(.titled), canBecomeMain: window.canBecomeMain, size: window.frame.size,
      isMiniaturized: window.isMiniaturized, isVisible: window.isVisible)
  }

  #if DEBUG
  /// One log line when the choice changes, so a headed check can read which window was taken for the workspace.
  private func describe(_ window: NSWindow?, state: CorcPanelPlacement.Workspace) {
    let line = "workspace window: id=\(window?.identifier?.rawValue ?? "none") title=\(window?.title ?? "none") state=\(state)"
    guard line != lastLogged else { return }
    lastLogged = line
    Self.log.info("\(line, privacy: .public)")
  }
  #endif
}
