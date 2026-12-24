import CoreGraphics

/// Where the avatar and the bubble sit inside Corc's one panel, and where the panel sits on a display (plan §4.7).
/// Pure geometry on AppKit's axes (origin at the bottom left), so `swift test` covers it with no window.
///
/// The avatar is the web view: Corc's art plus the room his wave and arm stretch need, so it is wider than tall
/// (the page's viewBox is 1664 by 1199). The AVATAR is the anchor everywhere: docked, floating and when the bubble
/// opens, closes or changes size, his frame on screen never changes. The bubble goes around him: to his LEFT when
/// it fits on his display, else to his RIGHT; bottom aligned (growing up) when that fits, else top aligned
/// (growing down). `place` decides; the panel is the box around the two.
public enum CorcPanelLayout {
  /// The page's viewBox is 1664 by 1199 (`corc-bridge.js`): width over height of the avatar's web view.
  public static let avatarAspect: CGFloat = 1664.0 / 1199.0
  /// The old space between the bubble and the avatar's FRAME. Since F-2 (#84) it is only the base the visible gap is
  /// measured from: the owner sees this plus the clear margin inside the frame beside his head, and the bubble now
  /// goes into that margin (`gap(side:vertical:avatarWidth:)`).
  public static let bubbleGap: CGFloat = 8

  // Measured on `corc-vector.svg` (neutral pose, 2026-11-02): the art is 1312 units wide inside the page's 1664 unit
  // frame (176 units of room on each side), rasterised and read row by row for any non-transparent pixel. All are
  // fractions of the frame's WIDTH, so they scale with Small, Medium and Large. The head band is the rows from the
  // mouth line (y 563 from the top) up to the top of the head (y 250); the antenna above it is clear of the head.
  /// Frame's left edge to the art across the head band: 311 of 1664 units.
  public static let leftHeadClear: CGFloat = 311.0 / 1664.0
  /// Frame's right edge to the art across the head band: 284 of 1664 units.
  public static let rightHeadClear: CGFloat = 284.0 / 1664.0
  /// Frame's left edge to the nearest art at ANY height (the feet): 230 of 1664 units.
  public static let leftArtClear: CGFloat = 230.0 / 1664.0
  /// Frame's right edge to the nearest art at ANY height (the hand and arm, neutral pose): 224 of 1664 units.
  public static let rightArtClear: CGFloat = 224.0 / 1664.0
  /// The part of today's visible gap (bubble edge to the art across the head band) that stays, per side. Owner, 2026-11-02
  /// (F-2): "reduce the area between his head and the bubble by 50%". Retune these two numbers.
  public static let leftGapKept: CGFloat = 0.5
  public static let rightGapKept: CGFloat = 0.5
  /// The least clear space, in points, left between the bubble and any art, whatever the constants above say.
  public static let artMargin: CGFloat = 2
  /// The mouth line, as a fraction of the avatar's height above the avatar's bottom. A bottom aligned bubble
  /// (`.bottom`) has its bottom edge here, so a short bubble sits beside Corc's head, not his belly. Measured on
  /// `corc-vector.svg` (1199 units tall): the mouth clip spans y 525 to 600 from the top, centre 562, so
  /// (1199 - 562) / 1199 = 0.53. Retune this one number to move the bubble.
  public static let mouthLine: CGFloat = 0.53
  /// The smallest bubble worth showing: a bubble measured smaller than this counts as no bubble.
  public static let minimumBubble = CGSize(width: 40, height: 24)

  /// Which side of the avatar the bubble sits on.
  public enum BubbleSide: Equatable, Sendable { case left, right }
  /// Which edge of the avatar the bubble lines up with: `.bottom` grows up, `.top` grows down.
  public enum BubbleVertical: Equatable, Sendable { case bottom, top }

  /// Where the bubble sits around the avatar. The default is today's look: left, bottom aligned.
  public struct Arrangement: Equatable, Sendable {
    public var side: BubbleSide
    public var vertical: BubbleVertical
    public init(side: BubbleSide = .left, vertical: BubbleVertical = .bottom) {
      self.side = side
      self.vertical = vertical
    }
  }

  /// The bubble's two sizes (voice guide: "a bigger bubble only when the answer needs more than yes or no").
  /// The content measures itself; the panel only clamps what it measures to its size's limits.
  public enum BubbleSize: Equatable, Sendable, CaseIterable {
    /// A one-line ask with two buttons.
    case standard
    /// A choice of panes, a typed question or an answer.
    case large

    public var limit: CGSize {
      switch self {
      case .standard: CGSize(width: 280, height: 220)
      case .large: CGSize(width: 360, height: 420)
      }
    }
  }

  /// How far above the avatar's bottom the mouth line sits, for an avatar of `avatarHeight` points.
  public static func mouthOffset(avatarHeight: CGFloat) -> CGFloat {
    (avatarHeight * mouthLine).rounded()
  }

  /// The space between the bubble's inner edge and the avatar's frame, in points; negative means the bubble overlaps
  /// the frame's clear margin. The visible gap across the head band (bubble edge to art) becomes `kept` of today's
  /// (`bubbleGap` plus the clear margin). Then the bubble is stopped short of the art, with `artMargin` to spare: a
  /// `.bottom` bubble sits from the mouth line up, where the art is no nearer than the head band; a `.top` bubble
  /// hangs beside his body, so it answers to the nearest art at any height. Whole points, so edges stay sharp.
  public static func gap(
    side: BubbleSide, vertical: BubbleVertical, avatarWidth: CGFloat, kept: CGFloat? = nil
  ) -> CGFloat {
    let headClear = (side == .left ? leftHeadClear : rightHeadClear) * avatarWidth
    let anyClear = (side == .left ? leftArtClear : rightArtClear) * avatarWidth
    let spanClear = vertical == .bottom ? headClear : min(headClear, anyClear)
    let keep = kept ?? (side == .left ? leftGapKept : rightGapKept)
    let wanted = keep * (bubbleGap + headClear) - headClear
    return max(wanted, artMargin - spanClear).rounded()
  }

  /// The gap the side's ROOM is judged by: the larger of the two, so a bubble that fits the room never overruns it.
  private static func roomGap(side: BubbleSide, avatarWidth: CGFloat) -> CGFloat {
    max(
      gap(side: side, vertical: .bottom, avatarWidth: avatarWidth),
      gap(side: side, vertical: .top, avatarWidth: avatarWidth))
  }

  /// The avatar's web view for a height in points (Small 64, Medium 100, Large 150).
  public static func avatarSize(height points: Int) -> CGSize {
    let height = CGFloat(max(points, 1))
    return CGSize(width: (height * avatarAspect).rounded(), height: height)
  }

  /// The panel's layout for an avatar height and the bubble's measured content (nil or too small: no bubble).
  /// `maxBubble` is the room the display leaves the bubble; the bubble is narrowed or shortened to it.
  public static func geometry(
    avatarHeight points: Int, bubbleContent: CGSize?, bubbleSize: BubbleSize = .large,
    arrangement: Arrangement = Arrangement(), maxBubble: CGSize? = nil
  ) -> Geometry {
    let avatar = avatarSize(height: points)
    guard let content = bubbleContent, content.width >= minimumBubble.width, content.height >= minimumBubble.height else {
      return Geometry(
        avatar: avatar, bubble: .zero, panel: avatar, avatarOrigin: .zero, bubbleOrigin: .zero)
    }
    let limit = bubbleSize.limit
    let cap = maxBubble ?? CGSize(width: CGFloat.infinity, height: CGFloat.infinity)
    let bubble = CGSize(
      width: min(content.width, limit.width, cap.width).rounded(.up),
      height: min(content.height, limit.height, cap.height).rounded(.up))
    let mouthOffset = mouthOffset(avatarHeight: avatar.height)
    let isBottom = arrangement.vertical == .bottom
    // `.bottom`: the bubble's bottom edge is at the mouth line, so the panel reaches bubble + mouth offset.
    // `.top`: the bubble's top edge is the avatar's top edge, as before.
    let panelHeight = max(isBottom ? bubble.height + mouthOffset : bubble.height, avatar.height)
    // The gap can be negative: the bubble then overlaps the clear margin of his frame (never his art).
    let gap = gap(side: arrangement.side, vertical: arrangement.vertical, avatarWidth: avatar.width)
    let panel = CGSize(width: bubble.width + gap + avatar.width, height: panelHeight)
    let avatarX = arrangement.side == .left ? bubble.width + gap : 0
    let bubbleX = arrangement.side == .left ? 0 : avatar.width + gap
    let avatarY = arrangement.vertical == .bottom ? 0 : panel.height - avatar.height
    let bubbleY = isBottom ? mouthOffset : panel.height - bubble.height
    return Geometry(
      avatar: avatar, bubble: bubble, panel: panel,
      avatarOrigin: CGPoint(x: avatarX, y: avatarY), bubbleOrigin: CGPoint(x: bubbleX, y: bubbleY))
  }

  /// Where the bubble goes for an avatar on screen: its arrangement, the room it has, the panel's geometry and the
  /// panel's frame. The avatar's frame is the input and is never moved.
  public struct Placement: Equatable, Sendable {
    public let geometry: Geometry
    /// nil when there is no bubble (the next bubble chooses afresh).
    public let arrangement: Arrangement?
    /// The most room the display leaves the bubble; nil when no display is known.
    public let maxBubble: CGSize?
    public let panelFrame: CGRect
  }

  /// Places the panel around the avatar at `avatar` (screen coordinates). `displays` are the visible frames; the
  /// bubble stays inside the one nearest the avatar. `keeping` is the arrangement chosen when the bubble opened:
  /// it stays while it fits, so a streaming answer never flips sides. `previousCap` is the cap the bubble was last
  /// placed under: a bubble measured AT that cap was narrowed by it, so its true size is unknown and the side is
  /// chosen for the full size (else a narrowing would stick). The cap is returned only when it limits the bubble.
  public static func place(
    avatarHeight points: Int, bubbleContent: CGSize?, bubbleSize: BubbleSize = .large,
    avatar: CGRect, displays: [CGRect], keeping: Arrangement?, previousCap: CGSize? = nil
  ) -> Placement {
    let plain = geometry(avatarHeight: points, bubbleContent: bubbleContent, bubbleSize: bubbleSize)
    guard plain.hasBubble else {
      return Placement(geometry: plain, arrangement: nil, maxBubble: nil, panelFrame: avatar)
    }
    var arrangement = keeping ?? Arrangement()
    var maxBubble: CGSize?
    if let room = nearest(to: avatar, in: displays) {
      let wasNarrowed = previousCap.map { plain.bubble.width >= $0.width - 1 } ?? false
      let wasShortened = previousCap.map { plain.bubble.height >= $0.height - 1 } ?? false
      // The LARGE limit everywhere below: the measure re-picks `bubbleSize` on every pass (a capped bubble that
      // measures 280 by 220 or less turns `.standard`), so a limit read from it flaps and the cap would too.
      let largest = BubbleSize.large.limit
      let wantWidth = wasNarrowed ? max(plain.bubble.width, largest.width) : plain.bubble.width
      let wantHeight = wasShortened ? max(plain.bubble.height, largest.height) : plain.bubble.height
      let side = chooseSide(want: wantWidth, avatar: avatar, room: room, keeping: keeping?.side)
      let vertical = chooseVertical(want: wantHeight, avatar: avatar, room: room, keeping: keeping?.vertical)
      arrangement = Arrangement(side: side.choice, vertical: vertical.choice)
      let cap = CGSize(
        width: max(side.room, minimumBubble.width).rounded(.down), height: max(vertical.room, minimumBubble.height).rounded(.down))
      // The cap goes to the host only when it BINDS: the bubble would not fit without it. Once capped, it stays until
      // the room reaches the bubble size's limit (hysteresis): the capped view is smaller than the room, so "fits"
      // alone would drop the cap and the next measure would bring it back.
      // Per axis: an axis that does not bind is sent unbounded (.infinity), so a width-only cap never limits height.
      let wasCappedWide = previousCap?.width.isFinite ?? false
      let wasCappedHigh = previousCap?.height.isFinite ?? false
      let widthBinds = cap.width < wantWidth || (wasCappedWide && cap.width < largest.width)
      let heightBinds = cap.height < wantHeight || (wasCappedHigh && cap.height < largest.height)
      maxBubble =
        widthBinds || heightBinds
        ? CGSize(width: widthBinds ? cap.width : .infinity, height: heightBinds ? cap.height : .infinity) : nil
    }
    let laidOut = geometry(
      avatarHeight: points, bubbleContent: bubbleContent, bubbleSize: bubbleSize, arrangement: arrangement, maxBubble: maxBubble)
    let origin = CGPoint(x: avatar.minX - laidOut.avatarOrigin.x, y: avatar.minY - laidOut.avatarOrigin.y)
    return Placement(
      geometry: laidOut, arrangement: arrangement, maxBubble: maxBubble, panelFrame: CGRect(origin: origin, size: laidOut.panel))
  }

  /// Left when the bubble fits there, else right when it fits there, else the side with more room. A side already
  /// chosen is kept while the bubble fits it.
  private static func chooseSide(
    want: CGFloat, avatar: CGRect, room: CGRect, keeping: BubbleSide?
  ) -> (choice: BubbleSide, room: CGFloat) {
    let left = avatar.minX - roomGap(side: .left, avatarWidth: avatar.width) - room.minX
    let right = room.maxX - avatar.maxX - roomGap(side: .right, avatarWidth: avatar.width)
    func roomFor(_ side: BubbleSide) -> CGFloat { side == .left ? left : right }
    if let keeping, roomFor(keeping) >= want { return (keeping, roomFor(keeping)) }
    if left >= want { return (.left, left) }
    if right >= want { return (.right, right) }
    return left >= right ? (.left, left) : (.right, right)
  }

  /// Bottom aligned (growing up) when the bubble fits, else top aligned (growing down), else the side with more room.
  private static func chooseVertical(
    want: CGFloat, avatar: CGRect, room: CGRect, keeping: BubbleVertical?
  ) -> (choice: BubbleVertical, room: CGFloat) {
    // Growing up, the bubble starts at the mouth line, not at the avatar's bottom.
    let up = room.maxY - (avatar.minY + mouthOffset(avatarHeight: avatar.height))
    let down = avatar.maxY - room.minY
    func roomFor(_ vertical: BubbleVertical) -> CGFloat { vertical == .bottom ? up : down }
    if let keeping, roomFor(keeping) >= want { return (keeping, roomFor(keeping)) }
    if up >= want { return (.bottom, up) }
    if down >= want { return (.top, down) }
    return up >= down ? (.bottom, up) : (.top, down)
  }

  public struct Geometry: Equatable, Sendable {
    public let avatar: CGSize
    /// `.zero` when there is no bubble.
    public let bubble: CGSize
    public let panel: CGSize
    /// In the panel's own coordinates.
    public let avatarOrigin: CGPoint
    public let bubbleOrigin: CGPoint

    public var hasBubble: Bool { bubble != .zero }
  }

  // MARK: - On a display

  /// How far the docked panel sits from the workspace window's bottom right corner.
  public static let dockInset: CGFloat = 16
  /// How far the first floating spot sits from the display's bottom right corner.
  public static let floatingMargin: CGFloat = 24

  /// The frame (the avatar's, or any box) with its bottom right corner at `anchor`.
  public static func frame(size: CGSize, anchoredAt anchor: CGPoint) -> CGRect {
    CGRect(x: anchor.x - size.width, y: anchor.y, width: size.width, height: size.height)
  }

  /// The anchor (the avatar's bottom right corner) of a docked Corc: inside the workspace window's bottom right corner.
  public static func dockAnchor(workspaceFrame: CGRect) -> CGPoint {
    CGPoint(x: workspaceFrame.maxX - dockInset, y: workspaceFrame.minY + dockInset)
  }

  /// The anchor of the first floating spot: the display's bottom right corner.
  public static func defaultFloatingAnchor(visibleFrame: CGRect) -> CGPoint {
    CGPoint(x: visibleFrame.maxX - floatingMargin, y: visibleFrame.minY + floatingMargin)
  }

  /// `frame` moved the least that puts it inside the nearest of `displays` (their visible frames). A frame
  /// larger than every display is pinned to the top left corner of the nearest one. No display: unchanged.
  public static func clamped(_ frame: CGRect, toDisplays displays: [CGRect]) -> CGRect {
    guard let display = nearest(to: frame, in: displays) else { return frame }
    var result = frame
    result.origin.x = min(max(frame.minX, display.minX), max(display.maxX - frame.width, display.minX))
    result.origin.y = min(max(frame.minY, display.minY), max(display.maxY - frame.height, display.minY))
    return result
  }

  /// True when `anchor` lies on one of `displays`. A saved floating spot on a display that is gone is not.
  public static func isOnADisplay(_ anchor: CGPoint, displays: [CGRect]) -> Bool {
    displays.contains { $0.insetBy(dx: -1, dy: -1).contains(anchor) }
  }

  /// One display: its whole frame, and the part clear of the menu bar and the Dock.
  public struct Screen: Equatable, Sendable {
    public var frame: CGRect
    public var visibleFrame: CGRect
    public init(frame: CGRect, visibleFrame: CGRect) {
      self.frame = frame
      self.visibleFrame = visibleFrame
    }
  }

  /// The floating frame of a box of `size` (Corc passes the AVATAR's size, so the bubble never moves him): at the
  /// saved spot while that corner is on a display, else at the main display's first floating spot; then clamped into
  /// the visible frames. "On a display" reads the WHOLE frame, so a corner over the Dock or the menu bar is not a
  /// display that is gone: the clamp only moves the box clear of them.
  ///
  /// While the owner drags (`dragging` is the box's frame now), it keeps that corner: a measure in the middle of a
  /// drag never snaps it back to the saved spot, and nothing is clamped under the pointer.
  public static func floatingFrame(
    size: CGSize, saved: CGPoint?, screens: [Screen], mainVisibleFrame: CGRect?, dragging: CGRect? = nil
  ) -> CGRect {
    if let dragging { return frame(size: size, anchoredAt: CGPoint(x: dragging.maxX, y: dragging.minY)) }
    let anchor =
      saved.flatMap { isOnADisplay($0, displays: screens.map(\.frame)) ? $0 : nil }
      ?? mainVisibleFrame.map(defaultFloatingAnchor(visibleFrame:)) ?? .zero
    return clamped(frame(size: size, anchoredAt: anchor), toDisplays: screens.map(\.visibleFrame))
  }

  /// The in-memory spot of a Corc who was never dragged: his current corner, kept so a later placing does not follow
  /// the display with key focus. A saved spot needs no memory; no display (an empty list) remembers nothing. Never
  /// written to defaults: only a drag saves.
  public static func restingSpot(current: CGPoint?, saved: CGPoint?, avatar: CGRect, screens: [Screen]) -> CGPoint? {
    guard saved == nil, !screens.isEmpty else { return current }
    return current ?? corner(of: avatar)
  }

  /// Where a floating drag ends: the dropped frame moved the least that puts it inside the nearest display's visible
  /// frame. Its corner (`corner(of:)`) is the spot saved, so a drag that ends with the corner off every display, or
  /// under the Dock, keeps Corc on the display he was dropped on, never at the first spot.
  public static func droppedFrame(_ frame: CGRect, screens: [Screen]) -> CGRect {
    clamped(frame, toDisplays: screens.map(\.visibleFrame))
  }

  /// The avatar's anchor, and the spot saved: his bottom right corner.
  public static func corner(of frame: CGRect) -> CGPoint {
    CGPoint(x: frame.maxX, y: frame.minY)
  }

  /// The display the frame overlaps most; when it overlaps none, the closest one.
  private static func nearest(to frame: CGRect, in displays: [CGRect]) -> CGRect? {
    if let most = displays.max(by: { overlapArea(frame, $0) < overlapArea(frame, $1) }), overlapArea(frame, most) > 0 {
      return most
    }
    return displays.min { distance(frame, $0) < distance(frame, $1) }
  }

  private static func overlapArea(_ a: CGRect, _ b: CGRect) -> CGFloat {
    let overlap = a.intersection(b)
    return overlap.isNull ? 0 : overlap.width * overlap.height
  }

  private static func distance(_ a: CGRect, _ b: CGRect) -> CGFloat {
    let dx = max(b.minX - a.maxX, a.minX - b.maxX, 0)
    let dy = max(b.minY - a.maxY, a.minY - b.maxY, 0)
    return (dx * dx + dy * dy).squareRoot()
  }
}
