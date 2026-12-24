import AppKit
import SwiftUI
import XCTest

@testable import CorcAvatarHost

/// Q1's follow-ups to R1 (lane-raise K1–K3, 2026-10-30), headless and on real AppKit and SwiftUI views. K1: AppKit's
/// own key change for a press (a lost click-ordering race, a floating press, a press on SwiftUI's AppKit views) makes
/// the panel key only for a text input. K2: the bubble's link buttons are drawn by SwiftUI in the bubble host, so a
/// press lands on `CorcBubbleHostingView` (its delay and prevent, R1), and they look like SwiftUI's `.link`. K3: the
/// question field is typed so AutoFill leaves it alone. No window is ordered in.
@MainActor
final class CorcBubblePressTests: XCTestCase {
  override func setUp() async throws {
    _ = NSApplication.shared
  }

  private static func firstTextField(in view: NSView) -> NSTextField? {
    if let field = view as? NSTextField, field.isEditable { return field }
    return view.subviews.lazy.compactMap { firstTextField(in: $0) }.first
  }

  // MARK: K1

  /// ⟲ A real panel lets AppKit make it key for a press only when the view under it needs the panel key. Corc's layer
  /// and the bubble host do not; SwiftUI's text field does, so a press in the question field still takes key. Our own
  /// allowKey() is unaffected.
  func testAppKitMakesThePanelKeyOnlyForATextInput() throws {
    let host = CorcBubbleHostingView(bubble: AnyView(TextField("Ask Corc", text: .constant("")).frame(width: 200)))
    let content = CorcPanelContentView(avatarView: NSView(), bubbleView: host, avatarHeight: 100)
    content.bubbleContent = host.fittingSize
    let panel = CorcPanelWindow(contentView: content)
    defer { panel.close() }
    panel.setFrame(CGRect(origin: CGPoint(x: -30_000, y: -30_000), size: content.preferredSize), display: false)
    content.layoutSubtreeIfNeeded()
    XCTAssertTrue(panel.becomesKeyOnlyIfNeeded, "AppKit's own key change is for text inputs only")
    XCTAssertFalse(content.interaction.needsPanelToBecomeKey, "a press on Corc")
    XCTAssertFalse(host.needsPanelToBecomeKey, "a press on what the host draws")
    let field = try XCTUnwrap(Self.firstTextField(in: host))
    XCTAssertTrue(field.needsPanelToBecomeKey, "a press in the question field still makes the panel key")
    XCTAssertFalse(panel.canBecomeKey)
    panel.allowKey()
    XCTAssertTrue(panel.canBecomeKey, "our own path is unaffected")
    panel.disallowKey()
  }

  // MARK: K2

  /// The three shapes the bubble uses: the footer's links in a callout font, an ask's other choice at the small
  /// control size, a Help topic in the default font.
  private enum Shape: CaseIterable {
    case footer, small, topic

    func view(_ link: Bool) -> AnyView {
      func style(_ button: Button<Text>) -> AnyView {
        link ? AnyView(button.buttonStyle(.link)) : AnyView(button.buttonStyle(CorcLinkButtonStyle()))
      }
      switch self {
      case .footer:
        return AnyView(
          HStack {
            style(Button("Show 3 more") {})
            Spacer(minLength: 0)
            style(Button("Show less") {})
          }
          .font(.callout).frame(width: 240))
      case .small:
        return AnyView(style(Button("Open Settings") {}).controlSize(.small))
      case .topic:
        return AnyView(style(Button("Corc the Cyborg") {}))
      }
    }
  }

  /// ⟲ A press on each link lands on the bubble host itself, which delays and cancels its window ordering (R1).
  /// SwiftUI's `.link` puts an AppKit button there instead: the premise of K2.
  func testAPressOnALinkLandsOnTheBubbleHost() throws {
    for shape in Shape.allCases {
      for isLink in [false, true] {
        // A bubble the size of an ask's, the link at its top left.
        let bubble = shape.view(isLink).frame(width: 240, height: 60, alignment: .topLeading)
        let host = CorcBubbleHostingView(bubble: AnyView(bubble))
        let content = CorcPanelContentView(avatarView: NSView(), bubbleView: host, avatarHeight: 100)
        content.bubbleContent = host.fittingSize
        let panel = CorcPanelWindow(contentView: content)
        defer { panel.close() }
        panel.setFrame(CGRect(origin: CGPoint(x: -30_000, y: -30_000), size: content.preferredSize), display: false)
        content.layoutSubtreeIfNeeded()
        XCTAssertFalse(host.isHidden, "\(shape): the bubble shows")
        // Inside the link's first words (the host is flipped: its top is the content view's maxY).
        let words = CGPoint(x: host.frame.minX + 12, y: host.frame.maxY - 6)
        let hit = content.hitTest(words)
        if isLink {
          XCTAssertTrue(hit is NSButton, "\(shape): SwiftUI's .link is an AppKit button: \(String(describing: hit))")
        } else {
          XCTAssertTrue(hit === host, "\(shape): the press lands on \(String(describing: hit)), not the host")
        }
      }
    }
  }

  private func pixels(_ view: AnyView, dark: Bool) throws -> NSBitmapImageRep {
    let host = NSHostingView(rootView: view)
    host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    host.frame.size = host.fittingSize
    host.layoutSubtreeIfNeeded()
    let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: rep)
    return rep
  }

  /// What a drawing of a link shows: the horizontal extent of its ink (pixels at least half opaque) and the mean
  /// color of its solid ink.
  private struct Ink: Equatable {
    let left: Int
    let right: Int
    let red: Double
    let green: Double
    let blue: Double
  }

  private func ink(_ rep: NSBitmapImageRep) throws -> Ink {
    var (left, right, count) = (Int.max, -1, 0)
    var (red, green, blue) = (0.0, 0.0, 0.0)
    for y in 0..<rep.pixelsHigh {
      for x in 0..<rep.pixelsWide {
        guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB), c.alphaComponent > 0.5 else { continue }
        left = min(left, x)
        right = max(right, x)
        guard c.alphaComponent > 0.95 else { continue }
        count += 1
        red += c.redComponent
        green += c.greenComponent
        blue += c.blueComponent
      }
    }
    XCTAssertGreaterThan(count, 0, "no ink")
    let n = Double(max(count, 1))
    return Ink(left: left, right: right, red: red / n, green: green / n, blue: blue / n)
  }

  /// ⟲ Each link looks like SwiftUI's `.link`, light and dark: the same size, its ink in the same place within a
  /// hairline (2 pixels at the backing scale), and the same link color.
  func testTheLinksLookLikeSwiftUIsLink() throws {
    for shape in Shape.allCases {
      for dark in [false, true] {
        let ours = try pixels(shape.view(false), dark: dark)
        let link = try pixels(shape.view(true), dark: dark)
        let label = "\(shape) \(dark ? "dark" : "light")"
        XCTAssertEqual(ours.size, link.size, "\(label): the size changed")
        let (a, b) = (try ink(ours), try ink(link))
        XCTAssertLessThanOrEqual(abs(a.left - b.left), 2, "\(label): \(a) vs \(b)")
        XCTAssertLessThanOrEqual(abs(a.right - b.right), 2, "\(label): \(a) vs \(b)")
        for (x, y) in [(a.red, b.red), (a.green, b.green), (a.blue, b.blue)] {
          XCTAssertEqual(x, y, accuracy: 0.03, "\(label): the color changed: \(a) vs \(b)")
        }
      }
    }
  }

  // MARK: K2b: a link for VoiceOver and the pointer

  /// The bubble host of one link, in a real off-screen panel.
  private func hostedLink(_ isOurs: Bool) -> CorcBubbleHostingView {
    let link = isOurs ? AnyView(Button("Show less") {}.buttonStyle(CorcLinkButtonStyle())) : AnyView(Text("Show less"))
    let host = CorcBubbleHostingView(bubble: AnyView(link.frame(width: 240, height: 60, alignment: .topLeading)))
    let content = CorcPanelContentView(avatarView: NSView(), bubbleView: host, avatarHeight: 100)
    content.bubbleContent = host.fittingSize
    let panel = CorcPanelWindow(contentView: content)
    panel.setFrame(CGRect(origin: CGPoint(x: -30_000, y: -30_000), size: content.preferredSize), display: false)
    content.layoutSubtreeIfNeeded()
    addTeardownBlock { panel.close() }
    return host
  }

  /// ⟲ A link shows the pointing hand on hover (macOS 15's pointer style, as SwiftUI's `.link` button shows): SwiftUI
  /// tracks the pointer over it in the host, which plain words never ask for. The press still lands on the host.
  func testTheLinksShowAPointingHand() throws {
    guard #available(macOS 15, *) else { throw XCTSkip("macOS 14 has no pointer style") }
    let tracksPointer: (NSView) -> Bool = { view in view.trackingAreas.contains { $0.options.contains(.mouseMoved) } }
    XCTAssertFalse(tracksPointer(hostedLink(false)), "plain words: no pointer tracking (the premise)")
    let host = hostedLink(true)
    XCTAssertTrue(tracksPointer(host), "a link: SwiftUI tracks the pointer for its pointing hand")
    let words = CGPoint(x: host.frame.minX + 12, y: host.frame.maxY - 6)
    XCTAssertTrue(host.superview?.hitTest(words) === host, "the press still lands on the host (no raise, R1)")
  }

  /// ⟲ VoiceOver reads each link as a link (AXLink), as for SwiftUI's `.link`, not as a button: the style drops the
  /// button trait and adds the link trait, keeping the label and the press. SwiftUI builds no accessibility tree for a
  /// window that is not on screen, so this pins the style's source; Q1 reads the role on screen.
  func testTheLinksAreLinksForVoiceOver() throws {
    let source = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("Sources/CorcAvatarHost/Panel/CorcLinkButtonStyle.swift")
    let code = try String(contentsOf: source, encoding: .utf8)
    let body = try XCTUnwrap(code.range(of: "private struct CorcLinkLabel: View {")).upperBound
    let label = String(code[body...])
    let remove = try XCTUnwrap(label.range(of: ".accessibilityRemoveTraits(.isButton)"), "the button trait stays")
    let add = try XCTUnwrap(label.range(of: ".accessibilityAddTraits(.isLink)"), "no link trait")
    XCTAssertLessThan(remove.lowerBound, add.lowerBound)
    for forbidden in [".accessibilityHidden", ".accessibilityLabel(", ".accessibilityRemoveTraits(.isLink)"] {
      XCTAssertFalse(label.contains(forbidden), "the link changes its label or hides: \(forbidden)")
    }
  }

  // MARK: K3

  /// The shipped native input has a question content type rather than credential or one-time-code traits.
  func testTheQuestionFieldIsTypedSoAutoFillLeavesItAlone() throws {
    let field = CorcQuestionInput(frame: CGRect(x: 0, y: 0, width: 200, height: 28))
    XCTAssertEqual(field.contentType, CorcQuestionField.contentType)
    for autofilled: NSTextContentType in [.username, .password, .oneTimeCode, .emailAddress, .fullStreetAddress] {
      XCTAssertNotEqual(field.contentType, autofilled)
    }
    XCTAssertNil(NSTextField(frame: field.frame).contentType, "an untyped field (AutoFill guesses)")
  }
}
