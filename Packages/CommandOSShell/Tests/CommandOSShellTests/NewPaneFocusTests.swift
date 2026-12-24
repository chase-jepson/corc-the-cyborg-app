import AppKit
import XCTest

@testable import CommandOSShell

/// Owner ruling R2 (2026-10-02): a new shell or agent pane takes keyboard focus once its terminal is in
/// the window, unless the user moved on since the click that started it; once it has focus, a move the
/// user did not make goes back for a short hold. Off-screen windows that are never shown; only key
/// events are sent through the app (a sent click could make a window key).
@MainActor
final class NewPaneFocusTests: XCTestCase {
  private var window: NSWindow!
  private var other: NSWindow!
  private var content: NSView!
  private var editor: NSTextView!
  private var terminal: Terminal!
  private var claim: NewPaneFocus!

  /// A stand-in for SwiftTerm's view.
  final class Terminal: NSView {
    override var acceptsFirstResponder: Bool { true }
  }

  override func setUp() async throws {
    try await super.setUp()
    _ = NSApplication.shared
    window = Self.offScreenWindow()
    other = Self.offScreenWindow()
    content = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
    window.contentView = content
    terminal = Terminal(frame: NSRect(x: 0, y: 300, width: 800, height: 300))
    content.addSubview(terminal)
    editor = NSTextView(frame: NSRect(x: 0, y: 0, width: 800, height: 300))
    content.addSubview(editor)
    // The user was typing in the file.
    XCTAssertTrue(window.makeFirstResponder(editor))
  }

  override func tearDown() async throws {
    claim?.cancel()
    claim = nil
    window.close()
    other.close()
    window = nil
    other = nil
    try await super.tearDown()
  }

  private static func offScreenWindow() -> NSWindow {
    let window = QuietWindow(
      contentRect: NSRect(x: -10_000, y: -10_000, width: 800, height: 600), styleMask: [.titled],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    return window
  }

  private func key(in window: NSWindow, isARepeat: Bool = false) throws -> NSEvent {
    try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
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

  /// A fixed number of short run-loop turns: the hold puts focus back on a later turn.
  private func turns() {
    for _ in 0..<5 {
      RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
    }
  }

  // MARK: - Taking focus

  /// R2: the new pane takes typing from wherever it was, the file included, as VS Code's new terminal
  /// does.
  func testTheNewTerminalTakesFocusFromTheEditor() {
    claim = NewPaneFocus()
    XCTAssertTrue(claim.wantsFocus)

    XCTAssertTrue(claim.offer(terminal))

    XCTAssertTrue(window.firstResponder === terminal)
    XCTAssertEqual(claim.phase, .holding)
    XCTAssertFalse(claim.wantsFocus)
  }

  /// The pane's cell offers its terminal before SwiftUI has put it in the window: it takes focus on the
  /// offer that finds it there.
  func testATerminalNotYetInAWindowWaitsForIt() {
    terminal.removeFromSuperview()
    claim = NewPaneFocus()

    XCTAssertFalse(claim.offer(terminal))
    XCTAssertEqual(claim.phase, .waiting)
    XCTAssertTrue(window.firstResponder === editor)

    content.addSubview(terminal)
    XCTAssertTrue(claim.offer(terminal))
    XCTAssertTrue(window.firstResponder === terminal)
  }

  func testAHiddenTerminalWaits() {
    terminal.isHidden = true
    claim = NewPaneFocus()

    XCTAssertFalse(claim.offer(terminal))

    XCTAssertEqual(claim.phase, .waiting)
    XCTAssertTrue(window.firstResponder === editor)
  }

  // MARK: - The user moved on before the terminal was there

  /// "Starting shell…": the user typed in the file meanwhile. Those keys stay where they landed, and so
  /// does focus.
  func testAKeyPressedSinceTheClickKeepsFocusWhereItIs() throws {
    claim = NewPaneFocus()

    NSApp.sendEvent(try key(in: window))

    XCTAssertEqual(claim.phase, .done)
    XCTAssertFalse(claim.wantsFocus, "the pane would take the grid's focus")
    XCTAssertFalse(claim.offer(terminal))
    XCTAssertTrue(window.firstResponder === editor)
  }

  /// Settings, Help or Playbooks: a press in any CommandOS window is moving on.
  func testAKeyPressedInAnotherWindowCounts() throws {
    claim = NewPaneFocus()

    NSApp.sendEvent(try key(in: other))

    XCTAssertFalse(claim.offer(terminal))
    XCTAssertTrue(window.firstResponder === editor)
  }

  /// A click in the file, the tree or another session. (Sent straight to the claim's watch: a sent click
  /// could make the test window key.)
  func testEachMouseButtonPressedSinceTheClickKeepsFocusWhereItIs() throws {
    for type in [NSEvent.EventType.leftMouseDown, .rightMouseDown, .otherMouseDown] {
      let claim = NewPaneFocus()
      defer { claim.cancel() }

      try XCTUnwrap(claim.input).note(try mouse(type, in: window))

      XCTAssertFalse(claim.offer(terminal), "\(type)")
      XCTAssertTrue(window.firstResponder === editor, "\(type)")
    }
  }

  /// Return held on Launch repeats: not a new press.
  func testAKeyRepeatIsNotMovingOn() throws {
    claim = NewPaneFocus()

    NSApp.sendEvent(try key(in: window, isARepeat: true))

    XCTAssertTrue(claim.offer(terminal))
    XCTAssertTrue(window.firstResponder === terminal)
  }

  /// Edit ▸ Find chosen with the mouse puts typing in the Find bar, and no window sees that click.
  func testOpeningAMenuSinceTheClickKeepsFocusWhereItIs() {
    claim = NewPaneFocus()

    NotificationCenter.default.post(name: NSMenu.didBeginTrackingNotification, object: NSMenu())

    XCTAssertFalse(claim.offer(terminal))
    XCTAssertTrue(window.firstResponder === editor)
  }

  /// The user went to another app while the agent started: nothing changes behind their back.
  func testAnotherAppMadeActiveSinceTheClickKeepsFocusWhereItIs() {
    claim = NewPaneFocus()

    NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: NSApp)

    XCTAssertFalse(claim.offer(terminal))
    XCTAssertTrue(window.firstResponder === editor)
  }

  func testAFailedLaunchTakesNothing() {
    claim = NewPaneFocus()

    claim.cancel()

    XCTAssertFalse(claim.wantsFocus)
    XCTAssertFalse(claim.offer(terminal))
    XCTAssertTrue(window.firstResponder === editor)
  }

  // MARK: - The hold

  /// Something other than the user moves focus right after: a popover closing, or a removed button
  /// handing its focus on. It goes back to the terminal.
  func testWhileHoldingAMoveTheUserDidNotMakeGoesBack() {
    claim = NewPaneFocus()
    XCTAssertTrue(claim.offer(terminal))

    window.makeFirstResponder(editor)
    turns()

    XCTAssertTrue(window.firstResponder === terminal)
    XCTAssertEqual(claim.phase, .holding)
  }

  /// A click or a key ends the hold before the window acts on it: focus the user moves stays.
  func testWhileHoldingAMoveAfterAPressStays() throws {
    claim = NewPaneFocus()
    XCTAssertTrue(claim.offer(terminal))

    NSApp.sendEvent(try key(in: window))
    window.makeFirstResponder(editor)
    turns()

    XCTAssertTrue(window.firstResponder === editor)
    XCTAssertEqual(claim.phase, .done)
  }

  /// No tug of war: after three returns, a fourth move stays.
  func testTheHoldPutsFocusBackAtMostThreeTimes() {
    claim = NewPaneFocus()
    XCTAssertTrue(claim.offer(terminal))

    for round in 1...NewPaneFocus.maximumReturns {
      window.makeFirstResponder(editor)
      turns()
      XCTAssertTrue(window.firstResponder === terminal, "return \(round)")
    }
    window.makeFirstResponder(editor)
    turns()

    XCTAssertTrue(window.firstResponder === editor)
    XCTAssertEqual(claim.phase, .done)
  }

  func testTheHoldEnds() {
    claim = NewPaneFocus(holdPeriod: .milliseconds(50))
    XCTAssertTrue(claim.offer(terminal))

    let deadline = Date().addingTimeInterval(2)
    while claim.phase != .done, Date() < deadline {
      RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
    }
    XCTAssertEqual(claim.phase, .done)
    window.makeFirstResponder(editor)
    turns()

    XCTAssertTrue(window.firstResponder === editor)
  }

  /// The grid rebuilds the pane's cell (its scroll mode flips as a banner shows): the terminal moves to
  /// the new cell, and the window took its focus as it left the old one.
  func testATerminalMovedToANewCellTakesFocusBack() {
    claim = NewPaneFocus()
    XCTAssertTrue(claim.offer(terminal))
    let newCell = NSView(frame: NSRect(x: 0, y: 300, width: 800, height: 300))
    content.addSubview(newCell)

    terminal.removeFromSuperview()
    XCTAssertFalse(window.firstResponder === terminal)
    newCell.addSubview(terminal)
    turns()

    XCTAssertTrue(window.firstResponder === terminal)
  }

  /// Moves the terminal to a new cell, as a rebuild does: the window holds focus in between.
  private func rebuildCell() {
    let newCell = NSView(frame: NSRect(x: 0, y: 300, width: 800, height: 300))
    content.addSubview(newCell)
    terminal.removeFromSuperview()
    XCTAssertTrue(window.firstResponder === window, "the window does not hold focus between cells")
    newCell.addSubview(terminal)
    turns()
  }

  /// Review LOW-1: a popover's focus restore, the notifications banner, a warning banner and a scroll
  /// flip can rebuild the cell four times in the hold. Each only loses focus to the window, so none
  /// uses up a return, and typing ends in the terminal — not on the window, where keys drop.
  func testFourQuickRebuildsEndWithTheTerminalFocused() {
    claim = NewPaneFocus(holdPeriod: .seconds(30))
    XCTAssertTrue(claim.offer(terminal))

    for _ in 1...4 {
      rebuildCell()
    }

    XCTAssertTrue(window.firstResponder === terminal)
    XCTAssertEqual(claim.phase, .holding)
  }

  /// Rebuilds leave the returns for real takes: three still go back after them.
  func testTakesAfterRebuildsStillGoBack() {
    claim = NewPaneFocus(holdPeriod: .seconds(30))
    XCTAssertTrue(claim.offer(terminal))
    for _ in 1...4 {
      rebuildCell()
    }

    for round in 1...NewPaneFocus.maximumReturns {
      window.makeFirstResponder(editor)
      turns()
      XCTAssertTrue(window.firstResponder === terminal, "return \(round)")
    }
  }

  /// Focus lost over and over is a loop, not rebuilds: the hold stops.
  func testFocusLostOverAndOverEndsTheHold() {
    claim = NewPaneFocus(holdPeriod: .seconds(30))
    XCTAssertTrue(claim.offer(terminal))

    for _ in 0...NewPaneFocus.maximumLostReturns {
      rebuildCell()
    }

    XCTAssertEqual(claim.phase, .done)
  }

  /// Only another view that shows takes focus; the window, a hidden view and a view that left do not.
  /// A field being typed in is its field.
  func testWhatCountsAsTaken() throws {
    XCTAssertTrue(NewPaneFocus.isTaken(editor, in: window))
    XCTAssertFalse(NewPaneFocus.isTaken(window, in: window))
    XCTAssertFalse(NewPaneFocus.isTaken(nil, in: window))
    editor.isHidden = true
    XCTAssertFalse(NewPaneFocus.isTaken(editor, in: window))
    editor.isHidden = false
    let gone = Terminal()
    XCTAssertFalse(NewPaneFocus.isTaken(gone, in: window))
    let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 200, height: 24))
    content.addSubview(field)
    XCTAssertTrue(window.makeFirstResponder(field))
    XCTAssertTrue(NewPaneFocus.isTaken(window.firstResponder, in: window), "a field's editor is not its field")
  }

  /// The new cell's own offer puts it back too, when its terminal lands there later.
  func testANewCellsOfferPutsFocusBackWhileHolding() {
    claim = NewPaneFocus()
    XCTAssertTrue(claim.offer(terminal))
    window.makeFirstResponder(editor)

    XCTAssertTrue(claim.offer(terminal))

    XCTAssertTrue(window.firstResponder === terminal)
  }

  // MARK: - Lifetime

  /// The grid keeps a claim until a cell has seen it: a lapsed claim no cell saw still keeps the pane's
  /// first cell from taking focus on its own.
  func testAClaimIsSettledOnceOverAndSeen() throws {
    claim = NewPaneFocus()
    NSApp.sendEvent(try key(in: window))
    XCTAssertFalse(claim.isSettled)

    claim.offer(terminal)

    XCTAssertTrue(claim.isSettled)
  }

  func testAClaimThatTookFocusSettlesWhenTheHoldEnds() {
    claim = NewPaneFocus()
    claim.offer(terminal)
    XCTAssertFalse(claim.isSettled)

    claim.cancel()

    XCTAssertTrue(claim.isSettled)
  }

  /// A claim nobody keeps (its project's grid was closed) still ends at the next press, and is freed.
  func testAWaitingClaimIsFreedAtTheNextPress() throws {
    weak var released: NewPaneFocus?
    do {
      let claim = NewPaneFocus()
      released = claim
    }
    XCTAssertNotNil(released, "a waiting claim lives until the user moves on")

    NSApp.sendEvent(try key(in: window))

    XCTAssertNil(released)
  }
}
