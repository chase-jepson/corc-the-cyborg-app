import AppKit

/// The panel's content (plan §4.7): the avatar's web view, the transparent interaction layer over it, and, to its
/// left or right, the bubble. `CorcPanelLayout` decides every frame. The owner sets `bubbleContent` (what the bubble
/// measured), asks `CorcPanelLayout.place` for a `Placement` and hands it to `apply`; this view then lays out from that
/// one placement, the same one that sized the panel. Before the first `apply` it lays out the natural geometry.
@MainActor
public final class CorcPanelContentView: NSView {
  public let avatarView: NSView
  public let bubbleView: NSView
  public let interaction = CorcInteractionView()

  /// The avatar's height in points (Corc's size setting: 64, 100 or 150).
  public var avatarHeight: Int { didSet { if avatarHeight != oldValue { needsLayout = true } } }
  /// The bubble's measured content size; nil or tiny means no bubble.
  public var bubbleContent: CGSize? { didSet { if bubbleContent != oldValue { needsLayout = true } } }
  public var bubbleSize: CorcPanelLayout.BubbleSize = .large { didSet { if bubbleSize != oldValue { needsLayout = true } } }
  /// The placement the panel was last sized by. Layout and Corc's frame read this and nothing else, so a bubble that
  /// changes size before the next `apply` cannot move Corc inside a panel that still has the old size.
  public private(set) var applied: CorcPanelLayout.Placement?

  public init(avatarView: NSView, bubbleView: NSView, avatarHeight: Int) {
    self.avatarView = avatarView
    self.bubbleView = bubbleView
    self.avatarHeight = avatarHeight
    super.init(frame: .zero)
    addSubview(avatarView)
    addSubview(interaction)
    // The bubble goes LAST (on top): it overlaps the clear margin of Corc's frame (F-2), and a press there must reach
    // the bubble, not his interaction layer. It never covers his art, so a press on Corc still reaches him.
    addSubview(bubbleView)
    interaction.refusesPointsIn = bubbleView
    frame.size = geometry.panel
  }

  public required init?(coder: NSCoder) { nil }

  /// The natural geometry for the current avatar height and bubble: bubble left, bottom aligned, no cap.
  public var geometry: CorcPanelLayout.Geometry {
    CorcPanelLayout.geometry(avatarHeight: avatarHeight, bubbleContent: bubbleContent, bubbleSize: bubbleSize)
  }

  /// Takes the placement that sized the panel. The bubble view follows its room (`maxBubble`).
  public func apply(_ placed: CorcPanelLayout.Placement) {
    guard placed != applied else { return }
    applied = placed
    (bubbleView as? CorcBubbleHostingView)?.maxBubble = placed.maxBubble
    needsLayout = true
  }

  /// What is laid out now: the applied placement's geometry, else the natural one.
  private var laidOutGeometry: CorcPanelLayout.Geometry { applied?.geometry ?? geometry }

  /// Corc's cell inside the panel.
  public var avatarCell: CGRect {
    let laidOut = laidOutGeometry
    return CGRect(origin: laidOut.avatarOrigin, size: laidOut.avatar)
  }

  /// Corc's frame on screen for a panel at `panelFrame`. Read from the applied placement, never from view frames:
  /// those can already hold a newer bubble than the panel's size (a measure in the middle of a drag).
  public func avatarScreenFrame(panelFrame: CGRect) -> CGRect {
    let cell = avatarCell
    return CGRect(origin: CGPoint(x: panelFrame.minX + cell.minX, y: panelFrame.minY + cell.minY), size: cell.size)
  }

  /// The size the panel should have for the current avatar height and bubble.
  public var preferredSize: CGSize { geometry.panel }

  /// VoiceOver meets one button named "Corc" (the interaction layer, whose press is a click) and the shown bubble.
  /// The avatar's web content (a web area and an image, both "Corc") and any other view put under the layer (the
  /// App's native fallback picture) are left out.
  public override func accessibilityChildren() -> [Any]? {
    NSAccessibility.unignoredChildren(from: [bubbleView, interaction].filter { !$0.isHidden })
  }

  public override func layout() {
    super.layout()
    let geometry = laidOutGeometry
    // The panel is exactly the geometry's box, placed so the avatar stays where he is on screen.
    let avatarFrame = avatarCell
    avatarView.frame = avatarFrame
    interaction.frame = avatarFrame
    bubbleView.isHidden = !geometry.hasBubble
    bubbleView.frame = CGRect(origin: geometry.bubbleOrigin, size: geometry.bubble)
  }
}
