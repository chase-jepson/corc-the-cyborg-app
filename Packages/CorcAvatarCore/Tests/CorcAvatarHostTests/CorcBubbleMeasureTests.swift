import AppKit
import SwiftUI
import XCTest

@testable import CorcAvatarHost

@Observable
private final class FakeBubbleModel {
  var text: String?
}

private struct FakeBubbleView: View {
  let model: FakeBubbleModel
  var body: some View {
    if let text = model.text { Text(text).padding(8) }
  }
}

/// S2: the bubble's measure chain, through the REAL pieces the panel builds (the hosting view, the measure, the
/// content view, the panel), never by setting `bubbleContent` by hand. The fake bubble has the shape of the shell's
/// `CorcBubbleProviding` (this package cannot name the shell): `bubbleView()` and `observeContentChanges(_:)`.
@MainActor
final class CorcBubbleMeasureTests: XCTestCase {
  /// Calls `onChange` after every change of its content, as the seam asks.
  @MainActor
  private final class FakeBubble {
    let model = FakeBubbleModel()
    private var onChange: (@MainActor () -> Void)?
    func bubbleView() -> AnyView { AnyView(FakeBubbleView(model: model)) }
    func observeContentChanges(_ onChange: @escaping @MainActor () -> Void) { self.onChange = onChange }
    func show(_ text: String?) {
      model.text = text
      onChange?()
    }
  }

  private struct Chain {
    let bubble: FakeBubble
    let host: CorcBubbleHostingView
    let measure: CorcBubbleMeasure
    let content: CorcPanelContentView
    let panel: CorcPanelWindow
  }

  private var measured = 0

  /// Built in the App's order: the host, the measure, the content view, the panel; the bubble observed once.
  private func makeChain() -> Chain {
    _ = NSApplication.shared
    let bubble = FakeBubble()
    let host = CorcBubbleHostingView(bubble: bubble.bubbleView())
    let measure = CorcBubbleMeasure(host: host)
    measure.onMeasured = { [unowned self] in measured += 1 }
    let content = CorcPanelContentView(avatarView: NSView(), bubbleView: host, avatarHeight: 100)
    measure.content = content
    let panel = CorcPanelWindow(contentView: content)
    panel.setFrame(CGRect(origin: CGPoint(x: -30_000, y: -30_000), size: content.preferredSize), display: false)
    bubble.observeContentChanges { [weak measure] in measure?.schedule() }
    return Chain(bubble: bubble, host: host, measure: measure, content: content, panel: panel)
  }

  private func spin(upTo seconds: Double, until condition: () -> Bool) {
    let deadline = Date().addingTimeInterval(seconds)
    while !condition(), Date() < deadline {
      RunLoop.main.run(until: Date().addingTimeInterval(0.01))
    }
  }

  /// ⟲ Empty, then an ask, then empty again: each change the bubble reports reaches the content view's size and
  /// the panel's place.
  func testTheContentViewFollowsTheBubbleThroughTheRealChain() {
    let chain = makeChain()
    chain.measure.schedule()
    spin(upTo: 2) { measured >= 1 }
    XCTAssertNil(chain.content.bubbleContent, "an empty bubble measures nothing")
    XCTAssertFalse(chain.content.geometry.hasBubble)

    let before = measured
    chain.bubble.show("Pane \"web\" is waiting for you. Show it?")
    spin(upTo: 2) { chain.content.bubbleContent != nil }
    XCTAssertGreaterThan(measured, before, "the panel is placed again")
    XCTAssertTrue(chain.content.geometry.hasBubble)
    XCTAssertGreaterThan(chain.content.preferredSize.width, CorcPanelLayout.avatarSize(height: 100).width)
    chain.content.layoutSubtreeIfNeeded()
    XCTAssertFalse(chain.host.isHidden)
    XCTAssertEqual(chain.content.bubbleSize, .standard, "a one-line ask fits the standard bubble")

    chain.bubble.show(nil)
    spin(upTo: 2) { chain.content.bubbleContent == nil }
    XCTAssertNil(chain.content.bubbleContent)
    XCTAssertFalse(chain.content.geometry.hasBubble)
    XCTAssertEqual(chain.content.preferredSize, CorcPanelLayout.avatarSize(height: 100), "back to the avatar alone")
  }

  /// ⟲ The measure takes SwiftUI's own size changes (the host's invalidation) from the moment it is built, before
  /// the content view and the panel exist.
  func testTheHostsOwnSizeChangeReachesTheMeasure() {
    let chain = makeChain()
    spin(upTo: 0.3) { false }
    measured = 0
    chain.host.invalidateIntrinsicContentSize()
    spin(upTo: 2) { measured >= 1 }
    XCTAssertEqual(measured, 1)
  }

  /// ⟲ Many changes in one turn measure once.
  func testManyChangesInOneTurnMeasureOnce() {
    let chain = makeChain()
    spin(upTo: 0.3) { false }
    measured = 0
    chain.measure.schedule()
    chain.measure.schedule()
    chain.measure.schedule()
    spin(upTo: 2) { measured >= 1 }
    spin(upTo: 0.2) { false }
    XCTAssertEqual(measured, 1, "three changes in one turn, one measure")
  }

  /// A large measure picks the large bubble.
  func testABubbleBeyondTheStandardSizeIsLarge() {
    XCTAssertEqual(CorcBubbleMeasure.size(for: CGSize(width: 250, height: 90)), .standard)
    XCTAssertEqual(CorcBubbleMeasure.size(for: CGSize(width: 300, height: 90)), .large)
    XCTAssertEqual(CorcBubbleMeasure.size(for: CGSize(width: 250, height: 300)), .large)
    XCTAssertEqual(CorcBubbleMeasure.size(for: nil), .standard)
  }

  /// The hosting view acts on the first click: a press on an ask's button needs no key.
  func testTheBubbleHostAcceptsTheFirstClick() {
    let chain = makeChain()
    XCTAssertTrue(chain.host.acceptsFirstMouse(for: nil))
  }
}
