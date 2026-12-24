import AppKit

/// Which windows the user pressed a key or a mouse button in, from the moment the watch begins until
/// `stop()` (`KeyboardFocusReturn`, review LOW-A). After a project switch the new grid's focused
/// terminal takes focus as the grid is built (`GridTerminalFocus`), and a shown editor wins over it; a
/// press in that window since the switch means the user may have clicked or typed there, so focus is
/// theirs.
@MainActor
public final class WindowInputWatch {
  /// The events that count as a press.
  static let presses: NSEvent.EventTypeMask = [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]

  private var monitor: Any?
  private var windowNumbers: Set<Int> = []
  /// Told of each press as it is seen, before the window acts on it (`NewPaneFocus`).
  private var onPress: (@MainActor () -> Void)?

  /// Begins watching every event the app dispatches; `onPress` hears of each press until `stop()`.
  /// Call `stop()` when done.
  public init(onPress: (@MainActor () -> Void)? = nil) {
    self.onPress = onPress
    monitor = NSEvent.addLocalMonitorForEvents(matching: Self.presses) { [weak self] event in
      self?.note(event)
      return event
    }
  }

  /// A key or a mouse button was pressed in `window` since the watch began.
  public func sawInput(in window: NSWindow) -> Bool {
    windowNumbers.contains(window.windowNumber)
  }

  /// Ends the watch; what it saw stays.
  public func stop() {
    if let monitor {
      NSEvent.removeMonitor(monitor)
    }
    monitor = nil
    onPress = nil
  }

  /// A held key's repeats are not new presses: the chord that began the watch (⌃⌘2) repeats too.
  func note(_ event: NSEvent) {
    if event.type == .keyDown, event.isARepeat {
      return
    }
    windowNumbers.insert(event.windowNumber)
    onPress?()
  }
}
