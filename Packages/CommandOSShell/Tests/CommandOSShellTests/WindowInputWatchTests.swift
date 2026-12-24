import AppKit
import XCTest

@testable import CommandOSShell

/// Review LOW-A: a key or a mouse button pressed in the window after a project switch began tells
/// `KeyboardFocusReturn` that focus is where the user put it. Off-screen windows that are never shown;
/// only key events are sent through the app (a sent click could make a window key).
@MainActor
final class WindowInputWatchTests: XCTestCase {
  private var window: NSWindow!
  private var other: NSWindow!

  override func setUp() async throws {
    try await super.setUp()
    _ = NSApplication.shared
    window = Self.offScreenWindow()
    other = Self.offScreenWindow()
  }

  override func tearDown() async throws {
    window.close()
    other.close()
    window = nil
    other = nil
    try await super.tearDown()
  }

  private static func offScreenWindow() -> NSWindow {
    let window = QuietWindow(
      contentRect: NSRect(x: -10_000, y: -10_000, width: 200, height: 200), styleMask: [.titled],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    return window
  }

  private func key(_ type: NSEvent.EventType, in window: NSWindow, isARepeat: Bool = false) throws -> NSEvent {
    try XCTUnwrap(
      NSEvent.keyEvent(
        with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: window.windowNumber, context: nil, characters: "l", charactersIgnoringModifiers: "l",
        isARepeat: isARepeat, keyCode: 37))
  }

  private func mouse(_ type: NSEvent.EventType, in window: NSWindow) throws -> NSEvent {
    try XCTUnwrap(
      NSEvent.mouseEvent(
        with: type, location: NSPoint(x: 10, y: 10), modifierFlags: [],
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
        eventNumber: 1, clickCount: 1, pressure: 1))
  }

  func testAKeyPressedInTheWindowIsSeenThere() throws {
    let watch = WindowInputWatch()
    defer { watch.stop() }

    NSApp.sendEvent(try key(.keyDown, in: window))

    XCTAssertTrue(watch.sawInput(in: window))
    XCTAssertFalse(watch.sawInput(in: other), "a key in one window is not input in another")
  }

  func testNothingPressedIsNothingSeen() {
    let watch = WindowInputWatch()
    defer { watch.stop() }

    XCTAssertFalse(watch.sawInput(in: window))
  }

  func testAKeyReleasedIsNotAPress() throws {
    let watch = WindowInputWatch()
    defer { watch.stop() }

    NSApp.sendEvent(try key(.keyUp, in: window))

    XCTAssertFalse(watch.sawInput(in: window))
  }

  /// A held chord repeats: the repeat of ⌃⌘2, which began the switch, is not a new press.
  func testAKeyRepeatIsNotAPress() throws {
    let watch = WindowInputWatch()
    defer { watch.stop() }

    NSApp.sendEvent(try key(.keyDown, in: window, isARepeat: true))

    XCTAssertFalse(watch.sawInput(in: window))
  }

  func testEachMouseButtonPressedInTheWindowIsSeen() throws {
    XCTAssertEqual(WindowInputWatch.presses, [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown])
    for type in [NSEvent.EventType.leftMouseDown, .rightMouseDown, .otherMouseDown] {
      let watch = WindowInputWatch()
      defer { watch.stop() }

      watch.note(try mouse(type, in: window))

      XCTAssertTrue(watch.sawInput(in: window), "\(type)")
    }
  }

  /// `NewPaneFocus` hears of each press as it is seen, in any window; a repeat or a release is not one,
  /// and a stopped watch tells of nothing.
  func testOnPressHearsOfEachPressUntilStopped() throws {
    var presses = 0
    let watch = WindowInputWatch(onPress: { presses += 1 })

    NSApp.sendEvent(try key(.keyDown, in: window))
    NSApp.sendEvent(try key(.keyDown, in: other))
    NSApp.sendEvent(try key(.keyDown, in: window, isARepeat: true))
    NSApp.sendEvent(try key(.keyUp, in: window))
    XCTAssertEqual(presses, 2)

    watch.stop()
    NSApp.sendEvent(try key(.keyDown, in: window))
    XCTAssertEqual(presses, 2)
  }

  func testAStoppedWatchSeesNoLaterPress() throws {
    let watch = WindowInputWatch()
    watch.stop()

    NSApp.sendEvent(try key(.keyDown, in: window))

    XCTAssertFalse(watch.sawInput(in: window))
  }
}
