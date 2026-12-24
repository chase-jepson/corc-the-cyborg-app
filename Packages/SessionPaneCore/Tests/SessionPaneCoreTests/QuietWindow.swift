import AppKit

/// A main menu that takes every key equivalent it is asked about.
private final class KeyTakingMenu: NSMenu {
  override func performKeyEquivalent(with event: NSEvent) -> Bool { true }
}

/// Keeps a test run silent. `NSApp.sendEvent` plays the alert sound (`NSBeep`) for a key when no key window
/// takes it and no key equivalent in the main menu takes it. An off-screen test window is never the key window,
/// so a test that sends a key on purpose, to prove it is NOT handled, would play the sound in the
/// developer's headphones. The beep is inside AppKit, with no method to override.
/// While a `QuietWindow` is alive, the main menu is a `KeyTakingMenu`, so AppKit has nothing left to beep for.
/// Local monitors run before this step, so tests still see every key. Tests assert the handler result,
/// never the beep. `Scripts/gate.sh` counts the beeps at the system.
private enum QuietKeys {
  /// Windows alive now. Tests run on the main thread, so a plain counter is enough.
  nonisolated(unsafe) static var liveWindows = 0
  nonisolated(unsafe) static var menuBeforeTheTest: NSMenu?

  @MainActor
  static func windowMade() {
    if liveWindows == 0 {
      menuBeforeTheTest = NSApplication.shared.mainMenu
      NSApplication.shared.mainMenu = KeyTakingMenu()
    }
    liveWindows += 1
  }

  @MainActor
  static func windowGone() {
    liveWindows -= 1
    guard liveWindows == 0 else { return }
    NSApplication.shared.mainMenu = menuBeforeTheTest
    menuBeforeTheTest = nil
  }
}

/// A test window for tests that send keys through `NSApp.sendEvent`. No alert sound plays while one is alive.
class QuietWindow: NSWindow {
  override init(
    contentRect: NSRect, styleMask style: NSWindow.StyleMask, backing backingStoreType: NSWindow.BackingStoreType,
    defer flag: Bool
  ) {
    MainActor.assumeIsolated { QuietKeys.windowMade() }
    super.init(contentRect: contentRect, styleMask: style, backing: backingStoreType, defer: flag)
  }

  deinit { MainActor.assumeIsolated { QuietKeys.windowGone() } }
}
