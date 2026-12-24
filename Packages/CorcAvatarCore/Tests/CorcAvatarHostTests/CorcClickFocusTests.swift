import AppKit
import SwiftUI
import XCTest

@testable import CorcAvatarHost

@Observable
@MainActor
private final class FakeQuestionModel {
  var isOpen = false
  var draft = ""
  var submits = 0
  var isFieldEnabled = true
  /// The field's focus in this legacy SwiftUI fixture; the shipped native input has its own AppKit tests.
  var focusChanges: [Bool] = []
}

/// KVO hands its window over off the main actor's view; the tests run it on the main thread.
private struct Unchecked<Value>: @unchecked Sendable {
  let value: Value
}

private final class Recorder: @unchecked Sendable {
  var values: [Bool] = []
}

/// The workspace window. Never ordered in, so it reports itself on screen once the panel is its child (key goes back
/// only to a window on screen, `CorcPanelWindow.handsKeyBack`); reporting it earlier would order the child in.
private final class MainWindow: NSWindow {
  var isShown = false
  var isMinimized = false
  override var isVisible: Bool { isShown }
  override var isMiniaturized: Bool { isMinimized }
}

/// The shape U2 and U3 give the bubble: the question field shows only while the part is open; Return submits and
/// clears the draft; Escape closes (`onExitCommand`, as `CorcBubbleView` attaches it).
private struct FakeQuestionView: View {
  @Bindable var model: FakeQuestionModel
  let onEscape: () -> Void
  @FocusState private var isFocused: Bool

  var body: some View {
    if model.isOpen {
      TextField("Ask Corc a question", text: $model.draft)
        .frame(width: 200, height: 24)
        .focused($isFocused)
        .onChange(of: isFocused) { _, focused in model.focusChanges.append(focused) }
        .disabled(!model.isFieldEnabled)
        .onSubmit {
          model.submits += 1
          model.draft = ""
        }
        .onExitCommand { onEscape() }
    }
  }
}

/// Chase's ruling (2026-10-29): one click on Corc puts the cursor in his question field. Through the REAL pieces the
/// panel builds (the bubble host, the measure, the content view, the panel) and the App's glue in its shape: a click
/// on Corc opens or closes the part (`CorcBubbleProviding.avatarClicked`), then asks the measure to focus the field
/// while the part is open (`CorcPanelService.avatarClicked`); a close gives key back (`CorcQuestionFlow.close` →
/// `resignKeyFocus` → `disallowKey`). Docked: the panel is a child of a main window whose text view (the pane) has
/// the cursor. Key moves are faked (`FakeKeyWindows`); first responders and key events are real. No window is
/// ordered in.
@MainActor
final class CorcClickFocusTests: XCTestCase {
  private let keys = FakeKeyWindows()
  private var model: FakeQuestionModel!
  private var host: CorcBubbleHostingView!
  private var measure: CorcBubbleMeasure!
  private var content: CorcPanelContentView!
  private var panel: CorcPanelWindow!
  private var main: MainWindow!
  private var pane: NSTextView!
  private var resigns = 0
  /// What the panel's out-and-back-in did (the real one would order a window in): each call, and who had key then.
  private var reorders: [NSWindow?] = []
  private var isPanelShown = true
  private var isAppActive = false
  private var isButtonDown = false
  /// Whether the panel was key each time its first responder became a field editor (KVO).
  private let keyRecorder = Recorder()
  private var keyWhenFieldTookFocus: [Bool] { keyRecorder.values }
  private var observation: NSKeyValueObservation?

  override func setUp() async throws {
    _ = NSApplication.shared
    keys.install()
    let model = FakeQuestionModel()
    self.model = model
    host = CorcBubbleHostingView(bubble: AnyView(FakeQuestionView(model: model) { [unowned self] in close() }))
    measure = CorcBubbleMeasure(host: host)
    content = CorcPanelContentView(avatarView: NSView(), bubbleView: host, avatarHeight: 100)
    measure.content = content
    panel = CorcPanelWindow(contentView: content)
    panel.setFrame(CGRect(origin: CGPoint(x: -30_000, y: -30_000), size: content.preferredSize), display: false)
    // The App's placement: the measured size places the panel again.
    measure.onMeasured = { [unowned self] in
      panel.setFrame(CGRect(origin: panel.frame.origin, size: content.preferredSize), display: false)
    }
    panel.onResignKey = { [unowned self] in resigns += 1 }
    content.interaction.onClick = { [unowned self] in avatarClicked() }
    content.interaction.dragWindow = { _, _ in }
    content.interaction.isButtonDown = { [unowned self] in isButtonDown }
    measure.isPanelShown = { [unowned self] _ in isPanelShown }
    panel.isAppActive = { [unowned self] in isAppActive }
    panel.orderOutAndBackIn = { [unowned self] _ in reorders.append(NSApp.keyWindow) }

    main = MainWindow(
      contentRect: CGRect(x: -20_000, y: -20_000, width: 600, height: 400), styleMask: [.titled], backing: .buffered,
      defer: true)
    main.isReleasedWhenClosed = false
    pane = NSTextView(frame: CGRect(x: 0, y: 0, width: 400, height: 300))
    main.contentView?.addSubview(pane)
    XCTAssertTrue(main.makeFirstResponder(pane))
    main.addChildWindow(panel, ordered: .above)
    main.isShown = true
    main.makeKey()
    XCTAssertTrue(NSApp.keyWindow === main, "the fake key world is installed")

    let recorder = keyRecorder
    observation = panel.observe(\.firstResponder, options: [.new]) { window, _ in
      let panel = Unchecked(value: window)
      MainActor.assumeIsolated {
        if panel.value.firstResponder is NSText { recorder.values.append(panel.value.isKeyWindow) }
      }
    }
  }

  override func tearDown() async throws {
    observation = nil
    main?.removeChildWindow(panel)
    panel?.close()
    // A closed test window must not stay a key candidate for the next test.
    main?.isShown = false
    main?.close()
    // Every key a test sent reached a responder that took it, or the test checked where it went: the run is silent.
    let dropped = FakeKeyWindows.swallowedKeys.map { "\($0.key?.keyCode ?? 0) at \($0.responder)" }
    XCTAssertEqual(dropped, [], "a key nothing took (the app would beep)")
    keys.uninstall()
    // A key non-activating panel sets AppKit's own `NSApp.isActive`; the system never activated the test app, and no
    // window of it reached the screen.
    XCTAssertFalse(NSRunningApplication.current.isActive, "the test app never activated")
    XCTAssertNotEqual(NSWorkspace.shared.frontmostApplication?.processIdentifier, getpid())
    let onScreen = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
    let mine = onScreen.filter { ($0[kCGWindowOwnerPID as String] as? Int) == Int(getpid()) }
    XCTAssertTrue(mine.isEmpty, "a window reached the screen")
  }

  // MARK: The App's glue, in its shape

  /// `CorcPanelService.avatarClicked` → `CorcBubbleService.avatarClicked` (the model's rule: a click opens a closed
  /// part; it closes an open one with nothing typed), then the focus request while the part is open.
  private func avatarClicked() {
    if !model.isOpen {
      model.isOpen = true
      measure.schedule()
    } else if model.draft.isEmpty {
      close()
    }
    measure.focusTextInput(model.isOpen)
  }

  /// A close (Escape or a second click): the part goes and the flow gives key back (`resignKeyFocus`).
  private func close() {
    model.isOpen = false
    measure.schedule()
    panel.disallowKey()
  }

  // MARK: Helpers

  private func spin(upTo seconds: Double, until condition: () -> Bool) {
    let deadline = Date().addingTimeInterval(seconds)
    while !condition(), Date() < deadline {
      RunLoop.main.run(until: Date().addingTimeInterval(0.01))
    }
  }

  private func mouse(_ type: NSEvent.EventType, x: CGFloat, flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
    try XCTUnwrap(
      NSEvent.mouseEvent(
        with: type, location: CGPoint(x: x, y: 10), modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
        eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1))
  }

  /// A click on Corc himself: press and release with no move between.
  private func clickCorc() throws {
    content.interaction.mouseDown(with: try mouse(.leftMouseDown, x: 10))
    content.interaction.mouseUp(with: try mouse(.leftMouseUp, x: 10))
  }

  private func type(_ characters: String, keyCode: UInt16) throws {
    let event = try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: panel.windowNumber,
        context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false,
        keyCode: keyCode))
    FakeKeyWindows.whileSending(event) { panel.sendEvent(event) }
  }

  private var field: NSTextField? { panel.bubbleTextInput() as? NSTextField }

  /// The cursor is in the field: the panel's first responder is the field's editor.
  private var isCursorInField: Bool {
    guard let editor = field?.currentEditor() else { return false }
    return panel.firstResponder === editor
  }

  private func waitForTheCursorInTheField() {
    spin(upTo: 3) { panel.isKeyWindow && isCursorInField }
  }

  /// The pane has key again, with its cursor where it was; the panel can no longer take key by itself.
  private func assertKeyIsBackInThePane(_ message: String, line: UInt = #line) {
    XCTAssertTrue(NSApp.keyWindow === main, "\(message): key went back to the window that had it", line: line)
    XCTAssertTrue(main.firstResponder === pane, "\(message): the pane's cursor is where it was", line: line)
    XCTAssertFalse(panel.canBecomeKey, "\(message)", line: line)
    XCTAssertNil(panel.windowThatHadKey, "\(message)", line: line)
    XCTAssertTrue(reorders.isEmpty, "\(message): a window took key back, so the panel stays put", line: line)
  }

  // MARK: Item 1: a click that leaves the part open puts the cursor in the field

  /// ⟲ The opening click: the panel takes key, remembering the main window, then the cursor goes into the field.
  /// Typed keys and Return reach the field, never the pane.
  func testTheOpeningClickPutsTheCursorInTheFieldAndKeysNeverReachThePane() throws {
    try clickCorc()
    waitForTheCursorInTheField()
    XCTAssertTrue(NSApp.keyWindow === panel, "the opening click makes the panel key")
    XCTAssertTrue(isCursorInField, "the cursor is in the field")
    XCTAssertTrue(panel.windowThatHadKey === main, "the panel remembers the window that had key")
    XCTAssertTrue(main.firstResponder === pane, "the pane keeps its cursor")
    spin(upTo: 1) { model.focusChanges == [true] }
    XCTAssertEqual(model.focusChanges, [true], "SwiftUI's focus follows the field, as for a press in it")
    try type("h", keyCode: 4)
    try type("i", keyCode: 34)
    spin(upTo: 1) { model.draft == "hi" }
    XCTAssertEqual(model.draft, "hi", "the keys reach the field")
    try type("\r", keyCode: 36)
    spin(upTo: 1) { model.submits == 1 }
    XCTAssertEqual(model.submits, 1, "Return submits the question")
    XCTAssertEqual(pane.string, "", "no key, Return included, reaches the pane while the field is open")
  }

  /// ⟲ (e) The panel is key BEFORE the field takes the cursor, as for a press in the field.
  func testThePanelIsKeyBeforeTheFieldTakesTheCursor() throws {
    try clickCorc()
    waitForTheCursorInTheField()
    XCTAssertFalse(keyWhenFieldTookFocus.isEmpty, "the field took the cursor")
    XCTAssertEqual(keyWhenFieldTookFocus.first, true, "the field took the cursor before the panel was key")
  }

  /// ⟲ A click on an open part that does not close it (something typed) puts the cursor back in the field, and
  /// keeps the draft and its caret: nothing is selected, so no key replaces the draft.
  func testAClickThatKeepsTheDraftPutsTheCursorBackAfterIt() throws {
    try clickCorc()
    waitForTheCursorInTheField()
    try type("h", keyCode: 4)
    try type("i", keyCode: 34)
    spin(upTo: 1) { model.draft == "hi" }
    // The owner clicked the pane: key went there, the draft stays.
    main.makeKey()
    XCTAssertEqual(resigns, 1)
    XCTAssertTrue(NSApp.keyWindow === main)
    // Real AppKit keeps a window's first responder when it resigns key, so the real app most likely takes the "edit
    // left alone" branch (the caret stays where the owner left it: testAClickWhileTypingLeavesTheEditAlone). This
    // test clears the panel's cursor to drive the other branch: a field taking the cursor afresh selects nothing.
    panel.makeFirstResponder(nil)
    XCTAssertFalse(isCursorInField)
    try clickCorc()
    waitForTheCursorInTheField()
    XCTAssertTrue(model.isOpen, "a click with a draft keeps the part open")
    XCTAssertTrue(isCursorInField, "the cursor is back in the field")
    XCTAssertTrue(panel.windowThatHadKey === main)
    let editor = try XCTUnwrap(field?.currentEditor())
    XCTAssertEqual(editor.string, "hi")
    XCTAssertEqual(editor.selectedRange, NSRange(location: 2, length: 0), "the caret is after the draft, none selected")
    try type("!", keyCode: 18)
    spin(upTo: 1) { model.draft == "hi!" }
    XCTAssertEqual(model.draft, "hi!", "the next key adds to the draft")
  }

  /// ⟲ A click while the cursor is already in the field leaves the edit as it is (the caret stays put).
  func testAClickWhileTypingLeavesTheEditAlone() throws {
    try clickCorc()
    waitForTheCursorInTheField()
    try type("a", keyCode: 0)
    try type("b", keyCode: 11)
    spin(upTo: 1) { model.draft == "ab" }
    let editor = try XCTUnwrap(field?.currentEditor())
    editor.selectedRange = NSRange(location: 1, length: 0)
    try clickCorc()
    spin(upTo: 0.5) { false }
    XCTAssertTrue(isCursorInField)
    XCTAssertTrue(field?.currentEditor() === editor, "the same edit goes on")
    XCTAssertEqual(editor.selectedRange, NSRange(location: 1, length: 0), "the caret did not move")
  }

  // MARK: Item 3: every close gives key back to the pane, its cursor where it was

  /// ⟲ (c) Escape closes the field and gives key back.
  func testEscapeGivesKeyBackToThePane() throws {
    try clickCorc()
    waitForTheCursorInTheField()
    try type("x", keyCode: 7)
    try type("\u{1b}", keyCode: 53)
    spin(upTo: 1) { !model.isOpen }
    XCTAssertFalse(model.isOpen, "Escape reaches the field's close while it has the cursor")
    assertKeyIsBackInThePane("Escape")
    XCTAssertEqual(pane.string, "")
  }

  /// ⟲ (b, c) The second click closes the empty part, never takes key, and gives key back.
  func testTheSecondClickGivesKeyBackAndNeverTakesKey() throws {
    try clickCorc()
    waitForTheCursorInTheField()
    let requests = FakeKeyWindows.keyRequests.count
    try clickCorc()
    XCTAssertFalse(
      FakeKeyWindows.keyRequests.dropFirst(requests).contains { $0 === panel }, "the closing click asked for key")
    spin(upTo: 0.5) { false }
    XCTAssertFalse(model.isOpen)
    assertKeyIsBackInThePane("the second click")
    XCTAssertTrue(keyWhenFieldTookFocus.count == 1, "the closing click put no cursor anywhere")
  }

  /// ⟲ Key leaving the panel by a click elsewhere: AppKit gives key to that window; the panel can take key again
  /// only through a click on Corc or a press in the field.
  func testThePanelResigningKeyLeavesKeyWhereTheOwnerClicked() throws {
    try clickCorc()
    waitForTheCursorInTheField()
    let other = NSWindow(
      contentRect: CGRect(x: -25_000, y: -25_000, width: 200, height: 100), styleMask: [.titled], backing: .buffered,
      defer: true)
    other.isReleasedWhenClosed = false
    defer { other.close() }
    other.makeKey()
    XCTAssertTrue(NSApp.keyWindow === other)
    XCTAssertEqual(resigns, 1)
    XCTAssertFalse(panel.canBecomeKey)
    panel.makeKey()
    XCTAssertTrue(NSApp.keyWindow === other, "the panel cannot take key back by itself")
  }

  /// ⟲ (R1) The click paths order no window: the opening click, Esc, and the second click that closes the part ask
  /// for no order front (makeKeyAndOrderFront included), and each press on docked Corc cancels AppKit's own click
  /// ordering once.
  func testTheClickPathsOrderNoWindow() throws {
    let ordering = WindowOrderingCalls()
    ordering.install()
    defer { ordering.uninstall() }
    try clickCorc()
    waitForTheCursorInTheField()
    try type("\u{1b}", keyCode: 53)
    spin(upTo: 1) { !model.isOpen }
    assertKeyIsBackInThePane("Escape")
    try clickCorc()
    waitForTheCursorInTheField()
    try clickCorc()
    spin(upTo: 0.5) { false }
    XCTAssertFalse(model.isOpen, "the second click closed the part")
    XCTAssertEqual(WindowOrderingCalls.orders.map(\.selector), [], "a click path ordered a window")
    XCTAssertEqual(WindowOrderingCalls.prevents, 3, "each press cancels its click ordering")
  }

  // MARK: Item 2: what never takes key

  private func assertNeverTookKey(_ message: String, line: UInt = #line) {
    spin(upTo: 0.5) { false }
    XCTAssertFalse(FakeKeyWindows.keyRequests.contains { $0 === panel }, "\(message) asked for key", line: line)
    XCTAssertTrue(NSApp.keyWindow === main, "\(message) never takes key", line: line)
    XCTAssertFalse(panel.canBecomeKey, message, line: line)
    XCTAssertTrue(main.firstResponder === pane, message, line: line)
  }

  /// The click took key at once, and the measure gave it back: no field took the cursor.
  private func assertKeyWasTakenThenGivenBack(_ message: String, line: UInt = #line) {
    XCTAssertTrue(FakeKeyWindows.keyRequests.contains { $0 === panel }, "\(message): key at the click", line: line)
    spin(upTo: 0.5) { false }
    assertKeyIsBackInThePane(message, line: line)
    XCTAssertTrue(keyWhenFieldTookFocus.isEmpty, "\(message): no field took the cursor", line: line)
  }

  /// ⟲ (b, F2) A focus request with no field shown at the measure (the part closed) gives key back, and focusing
  /// with no field never takes key.
  func testARequestWithNoFieldShownGivesKeyBack() {
    measure.focusTextInput(true)
    assertKeyWasTakenThenGivenBack("a request with the part closed")
    XCTAssertFalse(panel.focusBubbleTextInput(), "no text input shows")
    XCTAssertFalse(panel.canBecomeKey)
  }

  /// ⟲ (F2) A field that can't take text: the key taken at the click goes back at the measure.
  func testAFieldThatCannotTakeTextGivesKeyBack() throws {
    model.isFieldEnabled = false
    try clickCorc()
    assertKeyWasTakenThenGivenBack("a click while the field can't take text")
    XCTAssertTrue(model.isOpen, "the part still opens")
  }

  /// ⟲ (F2) A request dropped before the measure (`focusTextInput(false)`) gives the key back and never runs.
  func testADroppedRequestGivesKeyBack() {
    model.isOpen = true
    measure.focusTextInput(true)
    measure.focusTextInput(false)
    assertKeyWasTakenThenGivenBack("a dropped request")
  }

  /// ⟲ (d) A drag of floating Corc, a press-and-slide on docked Corc, a right-click and a hover never take key.
  func testADragAPressAndSlideARightClickAndAHoverNeverTakeKey() throws {
    let layer = content.interaction
    layer.allowsDrag = true
    layer.mouseDown(with: try mouse(.leftMouseDown, x: 10))
    layer.mouseDragged(with: try mouse(.leftMouseDragged, x: 40))
    assertNeverTookKey("a drag of floating Corc")
    XCTAssertFalse(layer.isDragging, "the drag ended")
    XCTAssertFalse(model.isOpen, "a drag is not a click")

    layer.allowsDrag = false
    layer.mouseDown(with: try mouse(.leftMouseDown, x: 10))
    layer.mouseDragged(with: try mouse(.leftMouseDragged, x: 10 + CorcInteractionView.dragThreshold))
    layer.mouseUp(with: try mouse(.leftMouseUp, x: 10 + CorcInteractionView.dragThreshold))
    assertNeverTookKey("a press-and-slide on docked Corc")
    XCTAssertFalse(model.isOpen)

    layer.rightMouseDown(with: try mouse(.rightMouseDown, x: 10))
    layer.rightMouseUp(with: try mouse(.rightMouseUp, x: 10))
    panel.sendEvent(try mouse(.rightMouseDown, x: content.geometry.avatarOrigin.x + 10))
    assertNeverTookKey("a right-click on Corc")

    layer.mouseEntered(with: try mouse(.mouseMoved, x: 10))
    assertNeverTookKey("a hover")
    XCTAssertFalse(model.isOpen)
  }

  /// ⟲ (F3) A Control-click on Corc is a secondary click: no open, no key. A Control-drag of floating Corc still
  /// drags.
  func testAControlClickIsNoClickAndAControlDragStillDrags() throws {
    let layer = content.interaction
    layer.mouseDown(with: try mouse(.leftMouseDown, x: 10, flags: .control))
    layer.mouseUp(with: try mouse(.leftMouseUp, x: 10, flags: .control))
    assertNeverTookKey("a Control-click on Corc")
    XCTAssertFalse(model.isOpen, "a Control-click opens nothing")

    var drags = 0
    layer.dragWindow = { _, _ in drags += 1 }
    layer.allowsDrag = true
    isButtonDown = true
    layer.mouseDown(with: try mouse(.leftMouseDown, x: 10, flags: .control))
    layer.mouseDragged(with: try mouse(.leftMouseDragged, x: 40, flags: .control))
    XCTAssertEqual(drags, 1, "a Control-drag moves floating Corc")
    XCTAssertTrue(layer.isDragging)
    isButtonDown = false
    spin(upTo: 1) { !layer.isDragging }
    assertNeverTookKey("a Control-drag")

    try clickCorc()
    waitForTheCursorInTheField()
    XCTAssertTrue(isCursorInField, "a plain click still opens the field with the cursor in it")
  }

  // MARK: Item 1 (corc's addendum): a request never waits for a measure that does not come, and a drag or a hide
  // drops it

  /// ⟲ A click that keeps an open part open changes no size, so nothing else measures: the request asks for its own
  /// measure, and the cursor still goes back.
  func testAClickThatChangesNoSizeStillPutsTheCursorBack() throws {
    try clickCorc()
    waitForTheCursorInTheField()
    try type("a", keyCode: 0)
    spin(upTo: 1) { model.draft == "a" }
    main.makeKey()
    panel.makeFirstResponder(nil)
    let size = content.preferredSize
    measure.focusTextInput(true)
    waitForTheCursorInTheField()
    XCTAssertEqual(content.preferredSize, size, "nothing changed size")
    XCTAssertTrue(isCursorInField, "the request ran on its own measure")
    XCTAssertTrue(panel.windowThatHadKey === main)
  }

  /// ⟲ A drag of Corc under way when the measure comes drops the request.
  func testADragUnderWayDropsAPendingRequest() throws {
    model.isOpen = true
    measure.focusTextInput(true)
    let layer = content.interaction
    layer.allowsDrag = true
    isButtonDown = true
    layer.mouseDown(with: try mouse(.leftMouseDown, x: 10))
    layer.mouseDragged(with: try mouse(.leftMouseDragged, x: 40))
    XCTAssertTrue(layer.isDragging)
    spin(upTo: 0.5) { false }
    isButtonDown = false
    spin(upTo: 1) { !layer.isDragging }
    assertKeyWasTakenThenGivenBack("a request dropped by a drag")
  }

  /// ⟲ A panel hidden before the measure drops the request, and gives the key back.
  func testAHiddenPanelDropsAPendingRequest() {
    model.isOpen = true
    measure.focusTextInput(true)
    isPanelShown = false
    assertKeyWasTakenThenGivenBack("a request dropped by a hide")
  }

  /// ⟲ (F2) The click takes key AT ONCE: a key typed before the measure (Return included) goes to the panel, never
  /// the pane. The field then takes the cursor, and the window that had key is the one remembered at the click, not the
  /// panel (the second `allowKey()`, in `focusBubbleTextInput`, keeps it).
  func testTheClickTakesKeyAtOnceSoAnEarlyReturnNeverReachesThePane() throws {
    try clickCorc()
    XCTAssertTrue(NSApp.keyWindow === panel, "key moved at the click, before the measure")
    XCTAssertTrue(panel.windowThatHadKey === main)
    XCTAssertFalse(isCursorInField, "the field is not built yet")
    let early = try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: panel.windowNumber,
        context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
    // AppKit sends a key to the key window. No field exists yet, so nothing takes the Return: it ends at the panel's
    // `noResponder(for:)`, where the app beeps (accepted) and the test records it instead (silent).
    FakeKeyWindows.whileSending(early) { NSApp.keyWindow?.sendEvent(early) }
    XCTAssertEqual(pane.string, "", "the early Return never reached the pane")
    let swallowed = FakeKeyWindows.swallowedKeys
    XCTAssertEqual(swallowed.count, 1, "one key fell off the end of a responder chain")
    let responder = try XCTUnwrap(swallowed.first?.responder)
    let isInThePanel = responder === panel || (responder as? NSView)?.window === panel
    XCTAssertTrue(isInThePanel, "it ended in the panel: \(responder)")
    XCTAssertEqual(swallowed.first?.key?.keyCode, 36, "it was the Return")
    FakeKeyWindows.forgetSwallowedKeys()
    waitForTheCursorInTheField()
    XCTAssertTrue(isCursorInField)
    XCTAssertTrue(panel.windowThatHadKey === main, "the second allowKey kept the window from the click")
    XCTAssertEqual(model.submits, 0)
    XCTAssertEqual(pane.string, "")
  }

  // MARK: Item 4: another app in front (corc's ADDENDUM 2)

  /// ⟲ The rule: out and back in only while the panel is key, no window of ours had key, Corc's app is not active,
  /// and no other window of ours could take key (shown, not minimized, able to become key). Every other case keeps
  /// today's path.
  func testTheOutAndBackInRule() {
    typealias Candidate = CorcPanelWindow.KeyCandidate
    let canTake = Candidate(isVisible: true, isMiniaturized: false, canBecomeKey: true)
    let hidden = Candidate(isVisible: false, isMiniaturized: false, canBecomeKey: true)
    let minimized = Candidate(isVisible: true, isMiniaturized: true, canBecomeKey: true)
    let neverKey = Candidate(isVisible: true, isMiniaturized: false, canBecomeKey: false)
    for isKey in [false, true] {
      for hadWindow in [false, true] {
        for isActive in [false, true] {
          for others in [[], [hidden, minimized, neverKey], [hidden, canTake]] {
            let rule = CorcPanelWindow.returnsKeyToTheAppInFront(
              isKey: isKey, hadWindowToHandBack: hadWindow, isAppActive: isActive, otherWindows: others)
            let expected = isKey && !hadWindow && !isActive && !others.contains(canTake)
            XCTAssertEqual(rule, expected, "key \(isKey), had \(hadWindow), active \(isActive), others \(others)")
          }
        }
      }
    }
    for one in [hidden, minimized, neverKey] {
      let rule = CorcPanelWindow.returnsKeyToTheAppInFront(
        isKey: true, hadWindowToHandBack: false, isAppActive: false, otherWindows: [one])
      XCTAssertTrue(rule, "\(one) cannot take key")
    }
  }

  /// Another app comes in front, then a click on Corc takes key with no window of ours to remember.
  private func openFromAnotherApp() throws {
    FakeKeyWindows.anotherAppInFront()
    XCTAssertNil(NSApp.keyWindow)
    try clickCorc()
    waitForTheCursorInTheField()
    XCTAssertTrue(NSApp.keyWindow === panel)
    XCTAssertNil(panel.windowThatHadKey, "no window of ours had key")
  }

  /// Floating: the panel leaves the main window, which is minimized or closed.
  private func floatWithTheMainWindow(minimized: Bool) {
    main.removeChildWindow(panel)
    if minimized { main.isMinimized = true } else { main.isShown = false }
  }

  /// The close went out and back in once, while the panel was key, and asked no window for key.
  private func assertKeyWentBackToTheAppInFront(_ message: String, requestsBefore: Int, line: UInt = #line) {
    XCTAssertEqual(reorders.count, 1, "\(message): out and back in once", line: line)
    XCTAssertTrue(reorders.first.flatMap { $0 } === panel, "\(message): while the panel was key", line: line)
    XCTAssertEqual(FakeKeyWindows.keyRequests.count, requestsBefore, "\(message): no makeKey anywhere", line: line)
    XCTAssertFalse(panel.canBecomeKey, message, line: line)
    XCTAssertTrue(main.firstResponder === pane, "\(message): the pane's cursor is untouched", line: line)
    XCTAssertEqual(pane.string, "", "\(message): no key reached the pane", line: line)
  }

  /// The known limit: no reorder and no makeKey; the panel keeps key, unable to take it again, until a click elsewhere.
  private func assertTheLimitRemains(_ message: String, requestsBefore: Int, line: UInt = #line) {
    XCTAssertTrue(reorders.isEmpty, "\(message): another window of ours could take key", line: line)
    XCTAssertEqual(FakeKeyWindows.keyRequests.count, requestsBefore, "\(message): no makeKey anywhere", line: line)
    XCTAssertTrue(NSApp.keyWindow === panel, "\(message): the keys stay with the panel", line: line)
    XCTAssertFalse(panel.canBecomeKey, message, line: line)
    XCTAssertEqual(pane.string, "", "\(message): no key reached the pane", line: line)
  }

  /// ⟲ Floating over another app with the main window minimized: Escape sends key back to that app.
  func testFloatingOverAnotherAppEscapeSendsKeyBackToThatApp() throws {
    floatWithTheMainWindow(minimized: true)
    try openFromAnotherApp()
    try type("x", keyCode: 7)
    let requests = FakeKeyWindows.keyRequests.count
    try type("\u{1b}", keyCode: 53)
    spin(upTo: 1) { !model.isOpen }
    assertKeyWentBackToTheAppInFront("Escape", requestsBefore: requests)
  }

  /// ⟲ The same for the second click, with the main window closed.
  func testFloatingOverAnotherAppTheSecondClickSendsKeyBackToThatApp() throws {
    floatWithTheMainWindow(minimized: false)
    try openFromAnotherApp()
    let requests = FakeKeyWindows.keyRequests.count
    try clickCorc()
    spin(upTo: 0.5) { false }
    assertKeyWentBackToTheAppInFront("the second click", requestsBefore: requests)
  }

  /// ⟲ Floating with Help or Settings open: that window could take key, so the limit remains.
  func testFloatingWithAnotherCorcWindowOpenKeepsTheLimit() throws {
    floatWithTheMainWindow(minimized: true)
    let help = MainWindow(
      contentRect: CGRect(x: -25_000, y: -25_000, width: 300, height: 200), styleMask: [.titled], backing: .buffered,
      defer: true)
    help.isReleasedWhenClosed = false
    help.isShown = true
    defer {
      help.isShown = false
      help.close()
    }
    try openFromAnotherApp()
    let requests = FakeKeyWindows.keyRequests.count
    try type("\u{1b}", keyCode: 53)
    spin(upTo: 1) { !model.isOpen }
    assertTheLimitRemains("Help open", requestsBefore: requests)
  }

  /// ⟲ Docked with Corc's window behind another app: the main window could take key, so the limit remains.
  func testDockedBehindAnotherAppKeepsTheLimit() throws {
    try openFromAnotherApp()
    XCTAssertTrue(panel.parent === main)
    let requests = FakeKeyWindows.keyRequests.count
    try clickCorc()
    spin(upTo: 0.5) { false }
    assertTheLimitRemains("docked behind another app", requestsBefore: requests)
  }

  /// ⟲ Corc's own app active with no window to hand back: today's path, no reorder.
  func testCorcsAppActiveKeepsTodaysPath() throws {
    floatWithTheMainWindow(minimized: false)
    try openFromAnotherApp()
    isAppActive = true
    let requests = FakeKeyWindows.keyRequests.count
    try clickCorc()
    spin(upTo: 0.5) { false }
    assertTheLimitRemains("Corc's app active", requestsBefore: requests)
  }

  // MARK: Item 5: VoiceOver's press is a click

  /// ⟲ VoiceOver's press on the "Corc" button takes the click's one path: the cursor goes into the field.
  func testVoiceOversPressPutsTheCursorInTheField() {
    XCTAssertTrue(content.interaction.accessibilityPerformPress())
    waitForTheCursorInTheField()
    XCTAssertTrue(NSApp.keyWindow === panel)
    XCTAssertTrue(isCursorInField)
  }
}
