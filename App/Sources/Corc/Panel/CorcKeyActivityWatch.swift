import AppKit

/// One local event monitor for key presses in every window of the app: the owner's activity for `.ownerActive`
/// (CT-200(b): typing in any pane counts; a click alone does not). `WindowInputWatch` shows the pattern but also
/// counts mouse buttons, which this must not. A held key's repeats are not new presses.
///
/// The init installs the monitor, so the panel service builds it in `start()`, never in its init.
@MainActor
final class CorcKeyActivityWatch {
  private var monitor: Any?
  private var onKey: (@MainActor () -> Void)?

  init(onKey: @escaping @MainActor () -> Void) {
    self.onKey = onKey
    monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
      if !event.isARepeat { self?.onKey?() }
      return event
    }
  }

  func stop() {
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
    onKey = nil
  }
}
