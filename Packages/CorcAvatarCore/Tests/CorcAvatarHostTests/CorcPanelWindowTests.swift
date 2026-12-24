import AppKit
import SwiftUI
import XCTest

@testable import CorcAvatarHost

/// A one-line ask with the question field above it, the shape U2 and U3 put in the bubble.
private struct AskWithField: View {
  @State private var draft = ""
  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      TextField("Ask Corc", text: $draft).frame(width: 200, height: 24)
      Button("Yes") {}.frame(width: 100, height: 30)
      Text("Pane web waits").frame(width: 200, height: 20)
    }
  }
}

/// The panel's window settings and geometry, headless: a real `CorcPanelWindow` far off screen, never ordered front.
/// The pixel reads draw into a 1x bitmap of the size in points (the main display's scale would double them).
@MainActor
final class CorcPanelWindowTests: XCTestCase {
  private final class ColorView: NSView {
    let color: NSColor
    init(_ color: NSColor) {
      self.color = color
      super.init(frame: .zero)
    }
    required init?(coder: NSCoder) { nil }
    override func draw(_ dirtyRect: NSRect) {
      color.setFill()
      bounds.fill()
    }
  }

  private func makePanel(avatarHeight: Int = 100) -> (CorcPanelWindow, CorcPanelContentView) {
    _ = NSApplication.shared
    let content = CorcPanelContentView(avatarView: ColorView(.red), bubbleView: ColorView(.blue), avatarHeight: avatarHeight)
    let panel = CorcPanelWindow(contentView: content)
    panel.setFrame(CGRect(origin: CGPoint(x: -30_000, y: -30_000), size: content.preferredSize), display: false)
    return (panel, content)
  }

  // MARK: - Window settings

  /// ⟲ Non-activating, borderless, transparent.
  func testThePanelIsNonActivatingBorderlessAndTransparent() {
    let (panel, _) = makePanel()
    XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel))
    XCTAssertTrue(panel.styleMask.contains(.borderless))
    XCTAssertFalse(panel.isOpaque)
    XCTAssertEqual(panel.backgroundColor, .clear)
    XCTAssertFalse(panel.hasShadow)
    XCTAssertFalse(panel.hidesOnDeactivate)
  }

  /// ⟲ Left out of the Window menu and out of ⌘` cycling, in every placement.
  func testThePanelIsOutOfTheWindowMenuAndOutOfCommandBacktick() {
    let (panel, _) = makePanel()
    XCTAssertTrue(panel.isExcludedFromWindowsMenu)
    for placement: CorcPanelPlacement in [.hidden, .docked, .floating(onTop: true), .floating(onTop: false)] {
      panel.apply(placement)
      XCTAssertTrue(panel.collectionBehavior.contains(.ignoresCycle), "\(placement)")
      XCTAssertTrue(panel.collectionBehavior.contains(.fullScreenAuxiliary), "\(placement)")
    }
  }

  /// ⟲ Never key, never main, until the question field takes key.
  func testThePanelTakesKeyOnlyWhenTheFieldAllowsIt() {
    let (panel, _) = makePanel()
    XCTAssertFalse(panel.canBecomeKey)
    XCTAssertFalse(panel.canBecomeMain)
    panel.makeKey()
    XCTAssertFalse(panel.isKeyWindow, "a makeKey from anywhere else must not make it key")
    panel.allowKey()
    XCTAssertTrue(panel.canBecomeKey)
    XCTAssertFalse(panel.canBecomeMain)
    panel.disallowKey()
    XCTAssertFalse(panel.canBecomeKey)
    panel.disallowKey()
  }

  // MARK: - Which press takes key (S1, S3)

  /// ⟲ M1a: only a mouse PRESS on a text INPUT makes the panel key through `sendEvent`. A press on Corc (no bubble
  /// hit), on a button or on words, and every other event, never does. (A CLICK on Corc that leaves the question part
  /// open takes key through `focusBubbleTextInput`: `CorcClickFocusTests`.)
  func testOnlyAMousePressOnATextInputTakesKey() {
    let field = NSTextField(string: "")
    let insideField = NSView()
    field.addSubview(insideField)
    let editor = NSTextView()
    XCTAssertTrue(editor.isEditable)
    for press in [NSEvent.EventType.leftMouseDown, .rightMouseDown] {
      XCTAssertTrue(CorcPanelWindow.takesKey(eventType: press, hit: field), "\(press) on the field")
      XCTAssertTrue(CorcPanelWindow.takesKey(eventType: press, hit: insideField), "\(press) inside the field")
      XCTAssertTrue(CorcPanelWindow.takesKey(eventType: press, hit: editor), "\(press) on the field editor")
      XCTAssertFalse(CorcPanelWindow.takesKey(eventType: press, hit: nil), "\(press) on Corc never takes key")
      XCTAssertFalse(CorcPanelWindow.takesKey(eventType: press, hit: NSButton(title: "Yes", target: nil, action: nil)), "\(press) on a button")
      XCTAssertFalse(CorcPanelWindow.takesKey(eventType: press, hit: NSTextField(labelWithString: "Pane web waits")), "\(press) on words")
      XCTAssertFalse(CorcPanelWindow.takesKey(eventType: press, hit: NSView()), "\(press) on the bubble's background")
    }
    let disabled = NSTextField(string: "")
    disabled.isEnabled = false
    XCTAssertFalse(CorcPanelWindow.takesKey(eventType: .leftMouseDown, hit: disabled))
    for other in [NSEvent.EventType.keyDown, .keyUp, .flagsChanged, .leftMouseUp, .leftMouseDragged, .mouseMoved, .scrollWheel] {
      XCTAssertFalse(CorcPanelWindow.takesKey(eventType: other, hit: field), "\(other) never takes key")
    }
  }

  private func makeBubblePanel() -> (CorcPanelWindow, CorcPanelContentView, NSView) {
    _ = NSApplication.shared
    let bubble = NSView(frame: CGRect(x: 0, y: 0, width: 250, height: 90))
    let content = CorcPanelContentView(avatarView: ColorView(.red), bubbleView: bubble, avatarHeight: 100)
    content.bubbleContent = CGSize(width: 250, height: 90)
    let panel = CorcPanelWindow(contentView: content)
    panel.setFrame(CGRect(origin: CGPoint(x: -30_000, y: -30_000), size: content.preferredSize), display: false)
    content.layoutSubtreeIfNeeded()
    return (panel, content, bubble)
  }

  private func press(_ type: NSEvent.EventType, at point: CGPoint, in panel: NSWindow) throws -> NSEvent {
    try XCTUnwrap(
      NSEvent.mouseEvent(
        with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1))
  }

  /// ⟲ The hit the rule reads: the view under a press in the shown bubble; nothing for a press on Corc or while the
  /// bubble is hidden.
  func testTheBubbleHitIsOnlyAPressInTheShownBubble() throws {
    let (panel, content, bubble) = makeBubblePanel()
    let geometry = content.geometry
    XCTAssertTrue(try panel.bubbleHit(press(.leftMouseDown, at: CGPoint(x: geometry.bubble.width / 2, y: geometry.bubbleOrigin.y + 10), in: panel)) === bubble)
    XCTAssertNil(try panel.bubbleHit(press(.leftMouseDown, at: CGPoint(x: geometry.avatarOrigin.x + 10, y: 10), in: panel)), "a press on Corc")
    content.bubbleContent = nil
    content.layoutSubtreeIfNeeded()
    XCTAssertNil(try panel.bubbleHit(press(.leftMouseDown, at: CGPoint(x: 10, y: 10), in: panel)), "no bubble shown")
  }

  /// ⟲ S3 through the REAL `sendEvent` and the REAL bubble host with SwiftUI content: a press on an ask's button
  /// (SwiftUI draws it, so the hit is the host itself) or on its words never lets the panel take key, and the host
  /// takes the first click; a press in the question field (SwiftUI's text field is an AppKit field) does. Whether
  /// the button's action runs on that first click needs a window on screen: a Q1 headed check.
  func testABubbleButtonPressNeverTakesKeyAndAFieldPressDoes() throws {
    _ = NSApplication.shared
    let host = CorcBubbleHostingView(bubble: AnyView(AskWithField()))
    let content = CorcPanelContentView(avatarView: ColorView(.red), bubbleView: host, avatarHeight: 100)
    content.bubbleContent = host.fittingSize
    let panel = CorcPanelWindow(contentView: content)
    panel.setFrame(CGRect(origin: CGPoint(x: -30_000, y: -30_000), size: content.preferredSize), display: false)
    content.layoutSubtreeIfNeeded()
    XCTAssertEqual(host.frame.size, CGSize(width: 200, height: 74), "the ask's layout moved: re-pin the points")
    // The host is flipped: the field is the top 24 points, the button the 30 below it, the words the bottom 20.
    let field = CGPoint(x: host.frame.minX + 50, y: host.frame.maxY - 12)
    let button = CGPoint(x: host.frame.minX + 50, y: host.frame.maxY - 39)
    let words = CGPoint(x: host.frame.minX + 50, y: host.frame.minY + 10)
    let corc = CGPoint(x: content.geometry.avatarOrigin.x + 10, y: 10)

    XCTAssertTrue(content.hitTest(button) === host, "SwiftUI draws the button: the hit is the host")
    XCTAssertTrue(host.acceptsFirstMouse(for: nil), "the first click reaches the button")
    for point in [button, words, corc] {
      panel.sendEvent(try press(.leftMouseDown, at: point, in: panel))
      XCTAssertFalse(panel.canBecomeKey, "a press at \(point) never lets the panel take key")
    }
    XCTAssertTrue(content.hitTest(field) is NSTextField, "SwiftUI's text field is an AppKit field")
    panel.sendEvent(try press(.leftMouseDown, at: field, in: panel))
    XCTAssertTrue(panel.canBecomeKey, "a press in the field lets the panel take key")
    panel.disallowKey()
  }

  /// ⟲ The text input a click on Corc focuses: the first shown, editable, enabled text field or text view in the
  /// bubble, depth first. A hidden one, a label, a disabled field and a bubble with none give nil.
  func testTheBubblesTextInputIsTheFirstShownEditableInput() {
    let bubble = NSView()
    let label = NSTextField(labelWithString: "Pane web waits")
    let hidden = NSTextField(string: "")
    hidden.isHidden = true
    let disabled = NSTextField(string: "")
    disabled.isEnabled = false
    let wrapper = NSView()
    let field = NSTextField(string: "")
    wrapper.addSubview(field)
    let later = NSTextField(string: "")
    for view in [label, hidden, disabled, wrapper, later] { bubble.addSubview(view) }
    XCTAssertTrue(CorcPanelWindow.firstTextInput(in: bubble) === field)
    field.isEditable = false
    XCTAssertTrue(CorcPanelWindow.firstTextInput(in: bubble) === later)
    wrapper.isHidden = true
    later.removeFromSuperview()
    XCTAssertNil(CorcPanelWindow.firstTextInput(in: bubble), "no shown input")
    let editor = NSTextView()
    bubble.addSubview(editor)
    XCTAssertTrue(CorcPanelWindow.firstTextInput(in: bubble) === editor)
    editor.isEditable = false
    XCTAssertNil(CorcPanelWindow.firstTextInput(in: bubble))
  }

  /// ⟲ With the bubble hidden there is no input to focus, and the panel never takes key.
  func testFocusingWithTheBubbleHiddenNeverTakesKey() {
    let (panel, content, bubble) = makeBubblePanel()
    bubble.addSubview(NSTextField(string: ""))
    XCTAssertNotNil(panel.bubbleTextInput())
    content.bubbleContent = nil
    content.layoutSubtreeIfNeeded()
    XCTAssertNil(panel.bubbleTextInput())
    XCTAssertFalse(panel.focusBubbleTextInput())
    XCTAssertFalse(panel.canBecomeKey)
  }

  // MARK: - Giving key back (L5)

  /// ⟲ Key goes back only to a window that is on screen and not minimized.
  func testKeyGoesBackOnlyToAVisibleWindowThatIsNotMinimized() {
    XCTAssertTrue(CorcPanelWindow.handsKeyBack(isVisible: true, isMiniaturized: false))
    XCTAssertFalse(CorcPanelWindow.handsKeyBack(isVisible: true, isMiniaturized: true), "a minimized window")
    XCTAssertFalse(CorcPanelWindow.handsKeyBack(isVisible: false, isMiniaturized: false), "a closed or hidden window")
  }

  /// ⟲ When key leaves the panel by a click elsewhere (AppKit calls `resignKey()`), the remembered window is
  /// forgotten and the panel can no longer take key; the field's owner hears it.
  func testKeyLeavingThePanelForgetsTheWindowThatHadIt() {
    let (panel, _) = makePanel()
    let other = NSWindow(contentRect: CGRect(x: -20_000, y: -20_000, width: 200, height: 100), styleMask: [.titled], backing: .buffered, defer: true)
    other.isReleasedWhenClosed = false
    var resigned = 0
    panel.onResignKey = { resigned += 1 }
    panel.allowKey()
    panel.windowThatHadKey = other
    panel.resignKey()
    XCTAssertNil(panel.windowThatHadKey)
    XCTAssertFalse(panel.canBecomeKey)
    XCTAssertEqual(resigned, 1)
  }

  /// `disallowKey()` when the panel is not key forgets the window too, and never makes another window key.
  func testDisallowingKeyWhenNotKeyForgetsTheWindow() {
    let (panel, _) = makePanel()
    let other = NSWindow(contentRect: CGRect(x: -20_000, y: -20_000, width: 200, height: 100), styleMask: [.titled], backing: .buffered, defer: true)
    other.isReleasedWhenClosed = false
    panel.allowKey()
    panel.windowThatHadKey = other
    panel.disallowKey()
    XCTAssertNil(panel.windowThatHadKey)
    XCTAssertFalse(panel.canBecomeKey)
    XCTAssertFalse(other.isKeyWindow)
  }

  /// ⟲ Floating: all Spaces, beside full-screen apps; above other windows only with Always on top.
  func testFloatingLevelAndSpacesFollowTheAlwaysOnTopSetting() {
    let (panel, _) = makePanel()
    panel.apply(.floating(onTop: true))
    XCTAssertEqual(panel.level, .floating)
    XCTAssertTrue(panel.collectionBehavior.contains(.canJoinAllSpaces))
    panel.apply(.floating(onTop: false))
    XCTAssertEqual(panel.level, .normal)
    XCTAssertTrue(panel.collectionBehavior.contains(.canJoinAllSpaces))
    panel.apply(.docked)
    XCTAssertEqual(panel.level, .normal, "a child window follows its parent")
    XCTAssertFalse(panel.collectionBehavior.contains(.canJoinAllSpaces), "docked, it follows the workspace window's Space")
  }

  /// A docked panel is a child window of the workspace window (so it moves with it) and can leave it.
  func testADockedPanelIsAChildOfTheWorkspaceWindowAndCanLeaveIt() {
    let (panel, _) = makePanel()
    let parent = NSWindow(contentRect: CGRect(x: -20_000, y: -20_000, width: 600, height: 400), styleMask: [.borderless], backing: .buffered, defer: true)
    parent.isReleasedWhenClosed = false
    parent.addChildWindow(panel, ordered: .above)
    XCTAssertTrue(parent.childWindows?.contains(panel) == true)
    XCTAssertTrue(panel.parent === parent)
    parent.removeChildWindow(panel)
    XCTAssertNil(panel.parent)
  }

  // MARK: - Geometry at the three sizes and the bubble's sizes

  private func pixels(of view: NSView) throws -> NSBitmapImageRep {
    let rep = try XCTUnwrap(
      NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: Int(view.bounds.width), pixelsHigh: Int(view.bounds.height), bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    rep.size = view.bounds.size
    view.cacheDisplay(in: view.bounds, to: rep)
    return rep
  }

  /// The pixel at a point of the view (AppKit axes: the bitmap's rows run from the top).
  private func color(_ rep: NSBitmapImageRep, atX x: CGFloat, y: CGFloat) -> NSColor? {
    rep.colorAt(x: Int(x), y: rep.pixelsHigh - 1 - Int(y))?.usingColorSpace(.deviceRGB)
  }

  private func isRed(_ c: NSColor?) -> Bool { (c?.redComponent ?? 0) > 0.9 && (c?.blueComponent ?? 1) < 0.1 && (c?.alphaComponent ?? 0) > 0.9 }
  private func isBlue(_ c: NSColor?) -> Bool { (c?.blueComponent ?? 0) > 0.9 && (c?.redComponent ?? 1) < 0.1 && (c?.alphaComponent ?? 0) > 0.9 }
  private func isClear(_ c: NSColor?) -> Bool { (c?.alphaComponent ?? 0) < 0.05 }

  /// ⟲ At Small, Medium and Large with no bubble: the panel is exactly the avatar, painted edge to edge.
  func testTheAvatarFillsThePanelAtEachSizeWithNoBubble() throws {
    for height in [64, 100, 150] {
      let (panel, content) = makePanel(avatarHeight: height)
      content.layoutSubtreeIfNeeded()
      let size = CorcPanelLayout.avatarSize(height: height)
      XCTAssertEqual(panel.frame.size, size, "\(height) pt")
      XCTAssertEqual(content.avatarView.frame, CGRect(origin: .zero, size: size))
      XCTAssertEqual(content.interaction.frame, content.avatarView.frame, "the interaction layer covers the avatar")
      XCTAssertTrue(content.bubbleView.isHidden)
      let rep = try pixels(of: content)
      XCTAssertTrue(isRed(color(rep, atX: 1, y: 1)), "\(height) pt: avatar corner")
      XCTAssertTrue(isRed(color(rep, atX: size.width - 2, y: size.height - 2)), "\(height) pt: far corner")
    }
  }

  /// ⟲ With the bubble at its standard and its large size: the bubble sits left, bottom aligned; the avatar keeps
  /// its place at the right edge; the corner between them stays clear.
  func testTheBubbleSitsLeftOfTheAvatarAtBothSizes() throws {
    for bubble in CorcPanelLayout.BubbleSize.allCases {
      for height in [64, 100, 150] {
        let (panel, content) = makePanel(avatarHeight: height)
        content.bubbleSize = bubble
        content.bubbleContent = bubble.limit
        let expected = CorcPanelLayout.geometry(avatarHeight: height, bubbleContent: bubble.limit, bubbleSize: bubble)
        panel.setContentSize(content.preferredSize)
        content.layoutSubtreeIfNeeded()
        XCTAssertEqual(panel.frame.size, expected.panel, "\(bubble) at \(height) pt")
        XCTAssertFalse(content.bubbleView.isHidden)
        XCTAssertEqual(content.bubbleView.frame, CGRect(origin: expected.bubbleOrigin, size: expected.bubble))
        XCTAssertEqual(content.avatarView.frame.maxX, expected.panel.width, "the avatar stays at the right edge")
        XCTAssertEqual(content.avatarView.frame.minY, 0)
        let rep = try pixels(of: content)
        XCTAssertTrue(isBlue(color(rep, atX: 2, y: expected.bubbleOrigin.y + 2)), "\(bubble)/\(height): bubble corner")
        XCTAssertTrue(isClear(color(rep, atX: 2, y: 2)), "\(bubble)/\(height): clear under the bubble, beside his lower body")
        XCTAssertTrue(isRed(color(rep, atX: expected.panel.width - 2, y: 2)), "\(bubble)/\(height): avatar corner")
        if expected.panel.height > CGFloat(height) {
          XCTAssertTrue(isClear(color(rep, atX: expected.panel.width - 2, y: expected.panel.height - 2)), "\(bubble)/\(height): clear above the avatar")
        }
      }
    }
  }

  /// ⟲ The bubble going away puts the panel back to the avatar's size, keeping the avatar's place.
  func testTheBubbleGoingAwayShrinksThePanelToTheAvatar() {
    let (panel, content) = makePanel()
    content.bubbleContent = CGSize(width: 250, height: 90)
    panel.setContentSize(content.preferredSize)
    XCTAssertGreaterThan(panel.frame.width, 139)
    content.bubbleContent = nil
    XCTAssertEqual(content.preferredSize, CorcPanelLayout.avatarSize(height: 100))
  }

  /// ⟲ The interaction layer: a click is a click, a press that drags is not, VoiceOver sees one button named Corc.
  func testTheInteractionLayerClicksHoversAndNamesTheButton() throws {
    let (_, content) = makePanel()
    let layer = content.interaction
    XCTAssertTrue(layer.isAccessibilityElement())
    XCTAssertEqual(layer.accessibilityRole(), .button)
    XCTAssertEqual(layer.accessibilityLabel(), "Corc")
    var clicks = 0
    var hovers = 0
    layer.onClick = { clicks += 1 }
    layer.onHover = { hovers += 1 }
    XCTAssertTrue(layer.accessibilityPerformPress())
    XCTAssertEqual(clicks, 1)
    XCTAssertTrue(layer.acceptsFirstMouse(for: nil))
    let down = try mouseEvent(.leftMouseDown, in: content)
    let up = try mouseEvent(.leftMouseUp, in: content)
    layer.mouseDown(with: down)
    layer.mouseUp(with: up)
    XCTAssertEqual(clicks, 2)
    layer.mouseEntered(with: try mouseEvent(.mouseMoved, in: content))
    XCTAssertEqual(hovers, 1)
  }

  private func mouseEvent(_ type: NSEvent.EventType, in content: NSView) throws -> NSEvent {
    try XCTUnwrap(
      NSEvent.mouseEvent(
        with: type, location: CGPoint(x: 10, y: 10), modifierFlags: [], timestamp: 0, windowNumber: content.window?.windowNumber ?? 0,
        context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
  }
}
