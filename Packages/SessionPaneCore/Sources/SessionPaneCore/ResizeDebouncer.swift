import Foundation

/// A terminal size in character cells.
public struct PaneSize: Sendable, Equatable {
  public let rows: UInt16
  public let columns: UInt16

  public init(rows: UInt16, columns: UInt16) {
    self.rows = rows
    self.columns = columns
  }

  /// Smaller than any real grid cell (a 3x3 grid in the narrowest window is about 11 columns; a cell
  /// always shows 2 rows). A size under this is a layout pass's momentary squeeze: the terminal view
  /// never takes it (its buffer would re-wrap every line) and the child never hears it.
  public static let smallestUsable = PaneSize(rows: 2, columns: 8)

  /// How much rounding a laid-out host may lose and still count as its size.
  static let layoutTolerance: CGFloat = 0.5

  /// Whether a terminal host of `width` × `height` points holds at least `smallestUsable` cells. The
  /// terminal's columns are the width after its scroller reserve (`reservedWidth`), as SwiftTerm counts
  /// them; half a point of rounding is forgiven, so a cell at exactly its minimum height counts.
  public static func isUsable(
    width: CGFloat, height: CGFloat, cellWidth: CGFloat, cellHeight: CGFloat, reservedWidth: CGFloat
  ) -> Bool {
    width - reservedWidth + layoutTolerance >= cellWidth * CGFloat(smallestUsable.columns)
      && height + layoutTolerance >= cellHeight * CGFloat(smallestUsable.rows)
  }
}

/// Sends a pane's PTY resize only once the size has been quiet for `quietPeriod`: a divider drag
/// re-lays the view every tick, and each PTY resize is a SIGWINCH that makes the child redraw. The
/// view itself still re-lays out live; only the child hears about the final size. A final size the
/// child already has is not sent again. A send that throws is not retried on its own; the size
/// is just not recorded as sent, so the next request for that same size sends it again. A size
/// under `minimum` (a layout pass's momentary squeeze) is ignored outright: never sent, and it does
/// not cancel the real size requested before it.
///
/// Not thread-safe by itself: call `request` only on `queue` (the main queue in the app).
public final class ResizeDebouncer: @unchecked Sendable {
  private let quietPeriod: TimeInterval
  private let queue: DispatchQueue
  private let minimum: PaneSize?
  private let send: (PaneSize) throws -> Void
  private var pending: DispatchWorkItem?
  private var lastSent: PaneSize?

  public init(
    quietPeriod: TimeInterval, queue: DispatchQueue = .main, minimum: PaneSize? = nil,
    send: @escaping (PaneSize) throws -> Void
  ) {
    self.quietPeriod = quietPeriod
    self.queue = queue
    self.minimum = minimum
    self.send = send
  }

  public func request(_ size: PaneSize) {
    if let minimum, size.rows < minimum.rows || size.columns < minimum.columns { return }
    pending?.cancel()
    let work = DispatchWorkItem { [weak self] in
      guard let self, self.lastSent != size else { return }
      // A failed resize left the child at its old size.
      guard (try? self.send(size)) != nil else { return }
      self.lastSent = size
    }
    pending = work
    queue.asyncAfter(deadline: .now() + quietPeriod, execute: work)
  }
}
