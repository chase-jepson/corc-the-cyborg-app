import Foundation

/// The region rule's fold for one Claude pane's view (cl5b): its looks, in order — each with the PTY frame the view drew
/// through and that frame's read time — and the inputs that may scroll its flow. The App keeps one per pane's view, on
/// the main actor, and drops it with the view (`TerminalViewStore`); a look at another PTY session's frame starts it
/// over (frame numbers restart per session, review-cl5d S2). A value type.
///
/// - Lead rows: a whole look whose lead rows differ from the last whole look's is a change at its frame's time; a look
///   with no box Corc can vouch for leaves no quiet time until the box is back; a half-drawn look is no reading
///   at all — it moves neither the quiet time nor the frame drawn (review-cl5d S3).
/// - The flow's bottom (review-cl5d M2): a look whose spinner sits on the flow's last row proves it
///   (`ClaudeLeadRegion`). The proof ends at an input that may scroll, a resize (a look at another size), a look with
///   no box (a dialog, the transcript view, Rewind, the history panel), a look that shows the scrolled marker or
///   another conversation (review-cl5b MUST-1), and a new session. A look at a frame read less
///   than `scrollSettleSeconds` after such an input proves nothing: the frame may predate Claude's redraw.
public struct ClaudeLeadRegionWatch: Sendable, Equatable {
  /// How long after an input that may scroll a frame must have been read to prove the bottom again: what a key needs
  /// to be drawn (`DraftTracker.boxSettleSeconds`).
  public static let scrollSettleSeconds = DraftTracker.boxSettleSeconds

  /// How far an input may move the flow (`PaneScrollInput` reads the bytes, in SessionPaneCore).
  public enum InputScroll: Sendable, Equatable {
    /// It may leave the bottom on any version: the wheel up, Page Up, anything unclassified.
    case anywhere
    /// It may on a version whose scroll inputs no probe measured; a probe proved it harmless where one did
    /// (`SignalSupport.provenScrollInputVersions`).
    case unlessProven
  }

  private var sessionID: UUID?
  private var lastRows: [String]?
  private var changedAt: Date?
  private var drawnThrough: UInt64?
  private var lastSize: ScreenSize?
  private var bottomProvenAt: Date?
  private var isScrolledUp = false
  private var scrollInputAt: Date?
  private var strictScrollInputAt: Date?

  private struct ScreenSize: Sendable, Equatable {
    let columns: Int
    let rows: Int
  }

  public init() {}

  private init(sessionID: UUID) {
    self.sessionID = sessionID
  }

  /// The view drew `screen` through frame `fedThrough` of PTY session `session`, that frame read at `time`.
  public func looking(at screen: PaneScreen, session: UUID, fedThrough: UInt64, at time: Date) -> ClaudeLeadRegionWatch {
    var next = session == sessionID ? self : ClaudeLeadRegionWatch(sessionID: session)
    switch ClaudeLeadRegion.read(screen) {
    case .redrawing:
      break
    case .unusable:
      next.lastRows = nil
      next.changedAt = nil
      next.drawnThrough = fedThrough
      next.bottomProvenAt = nil
      next.isScrolledUp = false
    case .lead(let rows, let showsFlowBottom):
      if next.changedAt == nil || next.lastRows != rows { next.changedAt = time }
      next.lastRows = rows
      next.drawnThrough = fedThrough
      let size = screen.view.map { ScreenSize(columns: $0.columns, rows: $0.rows) }
      if size != next.lastSize { next.bottomProvenAt = nil }
      // A resize drops the proof too, and not by the marker: it ends the scrolled words (CT-176).
      if size != next.lastSize { next.isScrolledUp = false }
      next.lastSize = size
      if showsFlowBottom {
        next.bottomProvenAt = time
        next.isScrolledUp = false
      } else if ClaudeLeadRegion.showsOffBottom(screen) {
        next.bottomProvenAt = nil
        next.isScrolledUp = ClaudeLeadRegion.showsScrolledMainView(screen)
      }
    }
    return next
  }

  /// An input that may scroll went to the pane at `time`.
  public func notingInput(_ scroll: InputScroll, at time: Date) -> ClaudeLeadRegionWatch {
    var next = self
    next.strictScrollInputAt = max(time, strictScrollInputAt ?? time)
    if scroll == .anywhere { next.scrollInputAt = max(time, scrollInputAt ?? time) }
    return next
  }

  /// What the watch says now; nil before its first whole look.
  public var snapshot: Snapshot? {
    guard let sessionID, let drawnThrough else { return nil }
    return Snapshot(
      sessionID: sessionID, drawnThrough: drawnThrough, quietSince: changedAt, bottomProvenAt: bottomProvenAt,
      scrollInputAt: scrollInputAt, strictScrollInputAt: strictScrollInputAt, isScrolledUp: isScrolledUp)
  }

  /// What a look read of the watch, for the verdict (`ClaudeLeadRegion.reading(on:of:)` resolves it per version).
  public struct Snapshot: Sendable, Equatable {
    public let sessionID: UUID
    public let drawnThrough: UInt64
    /// When the lead rows last changed; nil while the newest whole look has no box.
    public let quietSince: Date?
    /// The newest look that proved the flow's bottom since the last thing that drops the proof; nil: none.
    public let bottomProvenAt: Date?
    /// The newest input that may scroll on every version.
    public let scrollInputAt: Date?
    /// The newest input that may scroll on a version whose scroll inputs are unproven.
    public let strictScrollInputAt: Date?
    /// A look showed Claude's scrolled marker on its own row and dropped the proof of the bottom, and no look proved
    /// it again since (CT-176): the owner scrolled the pane up. A resize, a look with no box or a teammate's view ends
    /// it, so those keep today's words.
    public let isScrolledUp: Bool

    public init(
      sessionID: UUID, drawnThrough: UInt64, quietSince: Date?, bottomProvenAt: Date?, scrollInputAt: Date? = nil,
      strictScrollInputAt: Date? = nil, isScrolledUp: Bool = false
    ) {
      self.sessionID = sessionID
      self.drawnThrough = drawnThrough
      self.quietSince = quietSince
      self.bottomProvenAt = bottomProvenAt
      self.scrollInputAt = scrollInputAt
      self.strictScrollInputAt = strictScrollInputAt
      self.isScrolledUp = isScrolledUp
    }

    /// The flow is known to sit at its bottom: a proof stands, read at least `scrollSettleSeconds` after the newest
    /// input that may scroll on this version's list.
    public func isAtBottom(isScrollInputProven: Bool) -> Bool {
      guard let proven = bottomProvenAt else { return false }
      guard let input = isScrollInputProven ? scrollInputAt : strictScrollInputAt else { return true }
      return proven.timeIntervalSince(input) >= ClaudeLeadRegionWatch.scrollSettleSeconds
    }

    public func reading(isScrollInputProven: Bool) -> LeadRegionReading {
      LeadRegionReading(
        drawnThrough: drawnThrough, quietSince: quietSince, isAtBottom: isAtBottom(isScrollInputProven: isScrollInputProven),
        isScrolledUp: isScrolledUp)
    }
  }
}
