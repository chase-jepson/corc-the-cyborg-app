import AppKit
import ObjectiveC

/// Key focus for windows that never reach the screen. A test process is a background app: AppKit makes no window
/// key there, and a real non-activating key panel would take the owner's keyboard. While installed, `makeKey()` (and
/// `makeKeyAndOrderFront`, which then orders nothing in) moves a fake key the way AppKit does: only to a window that
/// can become key, the old key window's REAL `resignKey()` first, then the new one's `becomeKey()`.
/// `NSWindow.isKeyWindow` and `NSApplication.keyWindow` read the fake key. First responders stay real.
///
/// It also keeps the run silent: a key that no responder takes ends in `noResponder(for:)`, where AppKit plays the
/// alert sound (the gate's beep check counts it). While installed, that key is recorded instead (`swallowedKeys`),
/// with the responder that dropped it, so a test can assert where an unhandled key went.
@MainActor
final class FakeKeyWindows {
  /// Read on the main thread only (the tests and AppKit's getters run there).
  nonisolated(unsafe) private(set) static var key: NSWindow?
  /// Every window a `makeKey()` or `makeKeyAndOrderFront` was called on, in order (moved or not).
  nonisolated(unsafe) private(set) static var keyRequests: [NSWindow] = []
  /// Each key no responder took: the responder at the end of the chain, and the key `send(_:to:)` had in flight.
  nonisolated(unsafe) private(set) static var swallowedKeys: [(responder: NSResponder, key: NSEvent?)] = []
  nonisolated(unsafe) private static var keyInFlight: NSEvent?
  private var restores: [() -> Void] = []
  private var replaced: [Method] = []

  func install() {
    Self.key = nil
    Self.keyRequests = []
    Self.swallowedKeys = []
    let swallow: @convention(block) (NSResponder, Selector) -> Void = { responder, selector in
      guard selector == #selector(NSResponder.keyDown(with:)) else { return }
      FakeKeyWindows.swallowedKeys.append((responder, FakeKeyWindows.keyInFlight))
    }
    for cls in [NSResponder.self, NSWindow.self] {
      replace(cls, #selector(NSResponder.noResponder(for:)), with: swallow)
    }
    let isKey: @convention(block) (NSWindow) -> Bool = { $0 === FakeKeyWindows.key }
    replace(NSWindow.self, #selector(getter: NSWindow.isKeyWindow), with: isKey)
    let keyWindow: @convention(block) (NSApplication) -> NSWindow? = { _ in FakeKeyWindows.key }
    replace(NSApplication.self, #selector(getter: NSApplication.keyWindow), with: keyWindow)
    let makeKey: @convention(block) (NSWindow) -> Void = { window in
      MainActor.assumeIsolated { FakeKeyWindows.move(to: window) }
    }
    replace(NSWindow.self, #selector(NSWindow.makeKey), with: makeKey)
    let makeKeyAndOrderFront: @convention(block) (NSWindow, Any?) -> Void = { window, _ in
      MainActor.assumeIsolated { FakeKeyWindows.move(to: window) }
    }
    replace(NSWindow.self, #selector(NSWindow.makeKeyAndOrderFront(_:)), with: makeKeyAndOrderFront)
  }

  func uninstall() {
    restores.reversed().forEach { $0() }
    restores = []
    replaced = []
    Self.key = nil
    Self.keyRequests = []
    Self.swallowedKeys = []
  }

  /// Runs `send`, which sends `key`, naming it as the key in flight for `swallowedKeys`.
  static func whileSending(_ key: NSEvent, _ send: () -> Void) {
    keyInFlight = key
    defer { keyInFlight = nil }
    send()
  }

  /// A test that expected an unhandled key has checked it.
  static func forgetSwallowedKeys() {
    swallowedKeys = []
  }

  /// Another app comes in front: the key window resigns, and no window of the test has key.
  static func anotherAppInFront() {
    let old = key
    key = nil
    old?.resignKey()
  }

  private static func move(to window: NSWindow) {
    keyRequests.append(window)
    guard window.canBecomeKey, key !== window else { return }
    let old = key
    key = window
    old?.resignKey()
    window.becomeKey()
  }

  private func replace(_ cls: AnyClass, _ selector: Selector, with block: Any) {
    guard let method = class_getInstanceMethod(cls, selector) else { preconditionFailure("no \(selector) on \(cls)") }
    // A subclass that does not override the method shares it with its superclass: replace it once.
    guard !replaced.contains(method) else { return }
    replaced.append(method)
    let original = method_getImplementation(method)
    method_setImplementation(method, imp_implementationWithBlock(block))
    restores.append { method_setImplementation(method, original) }
  }
}
