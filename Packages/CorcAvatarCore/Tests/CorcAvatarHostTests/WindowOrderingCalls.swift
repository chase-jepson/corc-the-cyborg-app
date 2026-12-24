import AppKit
import ObjectiveC

/// Records the window ordering a test's code asks AppKit for, without ordering anything in: while installed,
/// `orderFront(_:)`, `orderFrontRegardless()`, `orderBack(_:)` and `order(_:relativeTo:)` are recorded and dropped,
/// and `makeKeyAndOrderFront(_:)` is recorded and then runs as it did (`FakeKeyWindows` replaces it: install that
/// first). `NSApp.preventWindowOrdering()` is counted, then runs (it only clears AppKit's pending click ordering).
///
/// A headless test cannot see the window server's order: AppKit drops a mouse event sent to a window that is not on
/// screen, so a press never reaches its ordering code. The tests pin the mechanism instead.
@MainActor
final class WindowOrderingCalls {
  /// Read on the main thread only.
  nonisolated(unsafe) private(set) static var orders: [(selector: String, window: NSWindow)] = []
  nonisolated(unsafe) private(set) static var prevents = 0
  private var restores: [() -> Void] = []

  func install() {
    Self.orders = []
    Self.prevents = 0
    let record: (Selector) -> @convention(block) (NSWindow, Any?) -> Void = { selector in
      { window, _ in WindowOrderingCalls.orders.append((NSStringFromSelector(selector), window)) }
    }
    for selector in [#selector(NSWindow.orderFront(_:)), #selector(NSWindow.orderBack(_:))] {
      replace(NSWindow.self, selector, with: record(selector))
    }
    let regardless: @convention(block) (NSWindow) -> Void = { window in
      WindowOrderingCalls.orders.append(("orderFrontRegardless", window))
    }
    replace(NSWindow.self, #selector(NSWindow.orderFrontRegardless), with: regardless)
    let relative: @convention(block) (NSWindow, Int, Int) -> Void = { window, _, _ in
      WindowOrderingCalls.orders.append(("orderWindow:relativeTo:", window))
    }
    replace(NSWindow.self, #selector(NSWindow.order(_:relativeTo:)), with: relative)
    wrapMakeKeyAndOrderFront()
    let prevent = #selector(NSApplication.preventWindowOrdering)
    guard let method = class_getInstanceMethod(NSApplication.self, prevent) else { preconditionFailure("no \(prevent)") }
    let original = unsafeBitCast(method_getImplementation(method), to: (@convention(c) (NSApplication, Selector) -> Void).self)
    let counted: @convention(block) (NSApplication) -> Void = { app in
      WindowOrderingCalls.prevents += 1
      original(app, prevent)
    }
    replace(NSApplication.self, prevent, with: counted)
  }

  func uninstall() {
    restores.reversed().forEach { $0() }
    restores = []
    Self.orders = []
    Self.prevents = 0
  }

  private func wrapMakeKeyAndOrderFront() {
    let selector = #selector(NSWindow.makeKeyAndOrderFront(_:))
    guard let method = class_getInstanceMethod(NSWindow.self, selector) else { preconditionFailure("no \(selector)") }
    let current = unsafeBitCast(method_getImplementation(method), to: (@convention(c) (NSWindow, Selector, Any?) -> Void).self)
    let recorded: @convention(block) (NSWindow, Any?) -> Void = { window, sender in
      WindowOrderingCalls.orders.append(("makeKeyAndOrderFront:", window))
      current(window, selector, sender)
    }
    replace(NSWindow.self, selector, with: recorded)
  }

  private func replace(_ cls: AnyClass, _ selector: Selector, with block: Any) {
    guard let method = class_getInstanceMethod(cls, selector) else { preconditionFailure("no \(selector) on \(cls)") }
    let original = method_getImplementation(method)
    method_setImplementation(method, imp_implementationWithBlock(block))
    restores.append { method_setImplementation(method, original) }
  }
}
