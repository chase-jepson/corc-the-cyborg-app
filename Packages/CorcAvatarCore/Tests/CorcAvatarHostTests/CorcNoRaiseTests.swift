import AppKit
import SwiftUI
import WebKit
import XCTest

@testable import CorcAvatarHost

/// Q1 (2026-10-30): a press on docked Corc raised his window group above the app in front, a right-click showed
/// WebKit's "Reload" menu, and VoiceOver met "Corc" three times. AppKit orders a window front at a LEFT mouse-down
/// unless the view under it says `shouldDelayWindowOrdering(for:)`; then the ordering waits for the mouse-up, and
/// `NSApp.preventWindowOrdering()` in between cancels it. Right and other mouse-downs order nothing. Docked only
/// (corc's ADDENDUM 3): floating Corc has no parent, so AppKit's ordering brings only him forward. A headless test
/// cannot see the window server's order (AppKit drops mouse events to a window that is not on screen), so these pin
/// the mechanism on the real views; Q1 checks the order on screen. No window is ordered in.
@MainActor
final class CorcNoRaiseTests: XCTestCase {
  private let ordering = WindowOrderingCalls()
  private var panels: [NSWindow] = []
  private var parents: [NSWindow] = []

  override func setUp() async throws {
    _ = NSApplication.shared
    ordering.install()
  }

  override func tearDown() async throws {
    for parent in parents {
      parent.childWindows?.forEach(parent.removeChildWindow)
      parent.close()
    }
    parents = []
    panels.forEach { $0.close() }
    panels = []
    ordering.uninstall()
    let onScreen = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
    XCTAssertFalse(onScreen.contains { ($0[kCGWindowOwnerPID as String] as? Int) == Int(getpid()) }, "a window reached the screen")
  }

  private func makePanel(avatar: NSView = NSView(), bubble: NSView = NSView(), bubbleContent: CGSize? = nil) -> (CorcPanelWindow, CorcPanelContentView) {
    let content = CorcPanelContentView(avatarView: avatar, bubbleView: bubble, avatarHeight: 100)
    content.bubbleContent = bubbleContent
    let panel = CorcPanelWindow(contentView: content)
    panel.setFrame(CGRect(origin: CGPoint(x: -30_000, y: -30_000), size: content.preferredSize), display: false)
    content.layoutSubtreeIfNeeded()
    panels.append(panel)
    return (panel, content)
  }

  /// Docks the panel: a child of a workspace window that is never ordered in.
  private func dock(_ panel: NSWindow) {
    let parent = NSWindow(
      contentRect: CGRect(x: -20_000, y: -20_000, width: 600, height: 400), styleMask: [.borderless], backing: .buffered,
      defer: true)
    parent.isReleasedWhenClosed = false
    parent.addChildWindow(panel, ordered: .above)
    parents.append(parent)
  }

  private func mouse(_ type: NSEvent.EventType, x: CGFloat = 10, flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
    try XCTUnwrap(
      NSEvent.mouseEvent(
        with: type, location: CGPoint(x: x, y: 10), modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
        eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1))
  }

  // MARK: R1: docked, a press never brings a window forward

  /// A click, a Control-click, then the drag the placement allows (floating: a drag start; docked: a press-and-slide)
  /// on Corc. Returns the prevents counted after each press; each press still does what it did, and nothing asks
  /// for an order.
  private func pressCorcEveryWay(_ layer: CorcInteractionView, line: UInt = #line) throws -> [Int] {
    var clicks = 0
    var drags = 0
    layer.onClick = { clicks += 1 }
    layer.dragWindow = { _, _ in drags += 1 }
    layer.isButtonDown = { false }
    let orders = WindowOrderingCalls.orders.count
    var prevents: [Int] = []
    layer.mouseDown(with: try mouse(.leftMouseDown))
    prevents.append(WindowOrderingCalls.prevents)
    layer.mouseUp(with: try mouse(.leftMouseUp))
    XCTAssertEqual(clicks, 1, "a click is still a click", line: line)
    layer.mouseDown(with: try mouse(.leftMouseDown, flags: .control))
    prevents.append(WindowOrderingCalls.prevents)
    layer.mouseUp(with: try mouse(.leftMouseUp, flags: .control))
    XCTAssertEqual(clicks, 1, "a Control-click is no click", line: line)
    let moved = 10 + CorcInteractionView.dragThreshold + (layer.allowsDrag ? 27 : 0)
    layer.mouseDown(with: try mouse(.leftMouseDown))
    prevents.append(WindowOrderingCalls.prevents)
    layer.mouseDragged(with: try mouse(.leftMouseDragged, x: moved))
    if !layer.allowsDrag { layer.mouseUp(with: try mouse(.leftMouseUp, x: moved)) }
    XCTAssertEqual(drags, layer.allowsDrag ? 1 : 0, "floating, a drag moves Corc; docked, a press-and-slide does not", line: line)
    XCTAssertEqual(clicks, 1, "a drag is no click", line: line)
    let asked = WindowOrderingCalls.orders.dropFirst(orders).map(\.selector)
    XCTAssertEqual(asked, [], "a press asked for an order", line: line)
    return prevents
  }

  /// ⟲ Docked: every press on Corc (a click, a Control-click, a press-and-slide) has its window ordering moved to the
  /// mouse-up and cancelled in the press itself, once per press.
  func testADockedPressOnCorcDelaysAndCancelsItsWindowOrdering() throws {
    let (panel, content) = makePanel()
    dock(panel)
    let layer = content.interaction
    for flags in [NSEvent.ModifierFlags(), .control, .shift, .option] {
      XCTAssertTrue(layer.shouldDelayWindowOrdering(for: try mouse(.leftMouseDown, flags: flags)), "flags \(flags.rawValue)")
    }
    XCTAssertEqual(try pressCorcEveryWay(layer), [1, 2, 3], "one prevent per press")
  }

  /// ⟲ Floating (no parent): AppKit's own ordering, which brings only Corc forward: no delay and no prevent, and a
  /// drag still moves him.
  func testAFloatingPressOnCorcKeepsAppKitsOrdering() throws {
    let (_, content) = makePanel()
    let layer = content.interaction
    layer.allowsDrag = true
    for flags in [NSEvent.ModifierFlags(), .control, .shift, .option] {
      XCTAssertFalse(layer.shouldDelayWindowOrdering(for: try mouse(.leftMouseDown, flags: flags)), "flags \(flags.rawValue)")
    }
    XCTAssertEqual(try pressCorcEveryWay(layer), [0, 0, 0], "no prevent")
  }

  /// ⟲ A press on what SwiftUI draws in the bubble host itself: docked, its window ordering is delayed and cancelled;
  /// floating, it is AppKit's. It still reaches SwiftUI either way.
  func testAPressOnTheBubbleHostDelaysAndCancelsOnlyDocked() throws {
    let host = CorcBubbleHostingView(bubble: AnyView(Text(verbatim: "Pane web waits").frame(width: 200, height: 40)))
    let (panel, _) = makePanel(bubble: host, bubbleContent: host.fittingSize)
    let press = try mouse(.leftMouseDown, x: 20)
    XCTAssertFalse(host.shouldDelayWindowOrdering(for: press), "floating")
    host.mouseDown(with: press)
    host.mouseUp(with: try mouse(.leftMouseUp, x: 20))
    XCTAssertEqual(WindowOrderingCalls.prevents, 0, "floating: no prevent")
    dock(panel)
    let orders = WindowOrderingCalls.orders.count
    XCTAssertTrue(host.shouldDelayWindowOrdering(for: press), "docked")
    host.mouseDown(with: press)
    XCTAssertEqual(WindowOrderingCalls.prevents, 1, "docked: cancelled at the press")
    host.mouseUp(with: try mouse(.leftMouseUp, x: 20))
    XCTAssertEqual(WindowOrderingCalls.orders.dropFirst(orders).map(\.selector), [], "a press asked for an order")
  }

  /// ⟲ The press under Corc lands on the layer: the web view under it is never the view under a press.
  func testAPressOnCorcLandsOnTheLayerNeverOnThePage() throws {
    let web = CorcAvatarWebView(frame: CGRect(x: 0, y: 0, width: 139, height: 100), configuration: WKWebViewConfiguration())
    let (_, content) = makePanel(avatar: web)
    let corc = CGPoint(x: content.interaction.frame.midX, y: content.interaction.frame.midY)
    XCTAssertTrue(content.hitTest(corc) === content.interaction)
    XCTAssertNil(web.hitTest(CGPoint(x: 10, y: 10)), "the page takes no press")
    content.interaction.removeFromSuperview()
    XCTAssertTrue(content.hitTest(corc) === content, "even with no layer, a press never reaches the page")
  }

  // MARK: R3: no context menu on Corc

  /// ⟲ The avatar's web view: a right-click never reaches WebKit, it offers no menu, and a menu WebKit still opens
  /// (Q1: "Reload") is empty when AppKit shows it. The host builds this web view.
  func testTheAvatarWebViewShowsNoContextMenu() throws {
    var webKitRightPresses = 0
    let method = try XCTUnwrap(class_getInstanceMethod(WKWebView.self, #selector(NSView.rightMouseDown(with:))))
    let original = method_getImplementation(method)
    let record: @convention(block) (WKWebView, NSEvent) -> Void = { _, _ in webKitRightPresses += 1 }
    method_setImplementation(method, imp_implementationWithBlock(record))
    defer { method_setImplementation(method, original) }

    let web = CorcAvatarWebView(frame: CGRect(x: 0, y: 0, width: 139, height: 100), configuration: WKWebViewConfiguration())
    let press = try mouse(.rightMouseDown)
    web.rightMouseDown(with: press)
    XCTAssertEqual(webKitRightPresses, 0, "the right-click reached WebKit")
    XCTAssertNil(web.menu(for: press))
    let menu = NSMenu()
    menu.addItem(withTitle: "Reload", action: nil, keyEquivalent: "")
    web.willOpenMenu(menu, with: press)
    XCTAssertEqual(menu.items.map(\.title), [], "WebKit's menu shows no item")

    let host = CorcWebHost(assets: .load()) { _ in }
    XCTAssertTrue(host.webView is CorcAvatarWebView, "the host builds Corc's web view")
  }

  // MARK: R4: VoiceOver meets one button named "Corc"

  /// What VoiceOver reads of an element: its label, else its title, else its value (a label's words are its cell's
  /// value).
  private func name(_ element: NSAccessibilityProtocol) -> String? {
    element.accessibilityLabel() ?? element.accessibilityTitle() ?? element.accessibilityValue() as? String
  }

  private func accessibilityTree(_ element: Any, depth: Int = 0) -> [NSAccessibilityProtocol] {
    guard depth < 12, let node = element as? NSAccessibilityProtocol else { return [] }
    let children = node.accessibilityChildren() ?? []
    return [node] + children.flatMap { accessibilityTree($0, depth: depth + 1) }
  }

  /// ⟲ A real panel (the host's web view with its page loaded, the App's fallback label "Corc" under the layer, and
  /// a shown bubble): the tree has exactly one element named "Corc", the layer's button with its press, and nothing
  /// of the avatar or the fallback.
  func testVoiceOverMeetsOneButtonNamedCorc() async throws {
    var isReady = false
    let host = CorcWebHost(assets: .load(), frame: CGRect(x: 0, y: 0, width: 139, height: 100), testScripts: [CorcWebHostTestCase.framePump]) { event in
      if case .ready = event { isReady = true }
    }
    let bubble = CorcBubbleHostingView(bubble: AnyView(Button("Yes") {}.frame(width: 120, height: 30)))
    let (panel, content) = makePanel(avatar: host.panelView, bubble: bubble, bubbleContent: bubble.fittingSize)
    let fallback = NSTextField(labelWithString: "Corc")
    content.addSubview(fallback, positioned: .below, relativeTo: content.interaction)
    fallback.frame = content.interaction.frame
    host.load()
    let deadline = Date().addingTimeInterval(20)
    while (!isReady || !(host.panelView.subviews.first is NSImageView)), Date() < deadline {
      try await Task.sleep(nanoseconds: 50_000_000)
    }
    XCTAssertTrue(isReady, "the page loaded")
    XCTAssertTrue(host.panelView.subviews.first is NSImageView, "the stationary avatar is mounted")
    var clicks = 0
    content.interaction.onClick = { clicks += 1 }

    let tree = accessibilityTree(panel)
    let named = tree.filter { name($0) == "Corc" }
    XCTAssertEqual(named.count, 1, "elements named Corc: \(named.map { String(describing: type(of: $0)) })")
    XCTAssertTrue(named.first === content.interaction, "the one Corc is the layer")
    XCTAssertEqual(content.interaction.accessibilityRole(), .button)
    let views = tree.compactMap { $0 as? NSView }
    XCTAssertFalse(views.contains { $0 === host.webView || $0.isDescendant(of: host.webView) }, "the web content is in the tree")
    XCTAssertFalse(tree.contains { $0 === fallback || $0 === fallback.cell }, "the fallback picture is in the tree")
    let children = content.accessibilityChildren() ?? []
    XCTAssertTrue(children.last as AnyObject === content.interaction)
    XCTAssertGreaterThan(children.count, 1, "the bubble stays in the tree")
    XCTAssertTrue(content.interaction.accessibilityPerformPress())
    XCTAssertEqual(clicks, 1, "VoiceOver's press is the click")
    await host.shutdown()
  }
}
