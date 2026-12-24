import AppKit

/// What the screen and the system say that pauses or calms Corc: the screen is locked, the displays sleep, Reduce
/// Motion is on. Three flags and one callback; the panel service reads them when it tells the director. A second
/// callback says the displays changed (one added, removed, moved or resized), so the panel places itself again.
@MainActor
final class CorcScreenWatch {
  private(set) var isLocked = false
  private(set) var isAsleep = false
  private(set) var reducesMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

  private var onChange: (@MainActor () -> Void)?
  private var onDisplaysChange: (@MainActor () -> Void)?
  private var distributed: [NSObjectProtocol] = []
  private var workspace: [NSObjectProtocol] = []
  private var displays: NSObjectProtocol?

  init(onChange: @escaping @MainActor () -> Void, onDisplaysChange: @escaping @MainActor () -> Void) {
    self.onChange = onChange
    self.onDisplaysChange = onDisplaysChange
    let distributedCenter = DistributedNotificationCenter.default()
    distributed = [
      (Notification.Name("com.apple.screenIsLocked"), true),
      (Notification.Name("com.apple.screenIsUnlocked"), false),
    ].map { name, locked in
      distributedCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated { self?.set(locked: locked) }
      }
    }
    let center = NSWorkspace.shared.notificationCenter
    workspace = [
      (NSWorkspace.screensDidSleepNotification, true),
      (NSWorkspace.screensDidWakeNotification, false),
    ].map { name, asleep in
      center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated { self?.set(asleep: asleep) }
      }
    }
    workspace.append(
      center.addObserver(forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated { self?.readReduceMotion() }
      })
    displays = NotificationCenter.default.addObserver(
      forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.onDisplaysChange?() }
    }
  }

  func stop() {
    distributed.forEach(DistributedNotificationCenter.default().removeObserver)
    workspace.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
    if let displays { NotificationCenter.default.removeObserver(displays) }
    distributed = []
    workspace = []
    displays = nil
    onChange = nil
    onDisplaysChange = nil
  }

  private func set(locked: Bool) {
    guard locked != isLocked else { return }
    isLocked = locked
    onChange?()
  }

  private func set(asleep: Bool) {
    guard asleep != isAsleep else { return }
    isAsleep = asleep
    onChange?()
  }

  private func readReduceMotion() {
    let now = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    guard now != reducesMotion else { return }
    reducesMotion = now
    onChange?()
  }
}
