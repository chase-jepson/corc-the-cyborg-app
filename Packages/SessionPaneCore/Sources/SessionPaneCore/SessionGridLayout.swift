import Foundation

/// Pure view state for the Sessions grid: the cell order, which cell has focus, which (if any) is
/// maximized, and Grid vs Single mode. The pane LIST itself comes from the registries — `reconcile`
/// folds each fresh list in, so focus and maximize can never point at a pane that is gone.
/// Every operation given an unknown id or index is a no-op.
public struct SessionGridLayout: Sendable, Equatable {
  public enum Mode: String, Sendable, CaseIterable {
    case grid
    case single
  }

  public private(set) var ids: [UUID] = []
  public private(set) var focusedID: UUID?
  public private(set) var maximizedID: UUID?
  public var mode: Mode = .grid

  public init() {}

  /// Adds a newly launched pane at the end and focuses it.
  public mutating func append(_ id: UUID) {
    guard !ids.contains(id) else { return }
    ids.append(id)
    focus(id)
  }

  /// Removes a pane. Focus moves to its right neighbour (left if it was last); maximize clears if the
  /// removed pane was maximized.
  public mutating func remove(_ id: UUID) {
    guard let index = ids.firstIndex(of: id) else { return }
    ids.remove(at: index)
    if maximizedID == id { maximizedID = nil }
    if focusedID == id {
      focusedID = ids.isEmpty ? nil : ids[min(index, ids.count - 1)]
    }
  }

  /// Swaps `old` for `new` in the same slot (Relaunch). Focus and maximize follow. If a refresh
  /// already appended `new` (an async Relaunch finishing between ticks), it moves into `old`'s slot.
  public mutating func replace(_ old: UUID, with new: UUID) {
    guard ids.contains(old), old != new else { return }
    ids.removeAll { $0 == new }
    guard let index = ids.firstIndex(of: old) else { return }
    ids[index] = new
    if focusedID == old { focusedID = new }
    if maximizedID == old { maximizedID = new }
  }

  /// Focus `id`. While a cell is maximized, the newly focused cell takes over the maximized view.
  public mutating func focus(_ id: UUID) {
    guard ids.contains(id) else { return }
    focusedID = id
    if maximizedID != nil { maximizedID = id }
  }

  /// Focus the cell at `index` (0-based, cell order) — ⌘1…⌘9.
  public mutating func focus(index: Int) {
    guard ids.indices.contains(index) else { return }
    focus(ids[index])
  }

  /// Maximize the focused cell, or restore if it already is.
  public mutating func toggleMaximize() {
    guard let focusedID else { return }
    maximizedID = maximizedID == nil ? focusedID : nil
  }

  /// Fold in the current live list: drop vanished ids (repairing focus/maximize), append new ones in
  /// the given order. Survivors keep their slots. Does not move focus to new panes unless nothing is
  /// focused.
  public mutating func reconcile(liveIDs: [UUID]) {
    let live = Set(liveIDs)
    for id in ids where !live.contains(id) {
      remove(id)
    }
    for id in liveIDs where !ids.contains(id) {
      ids.append(id)
    }
    if focusedID == nil { focusedID = ids.first }
  }

  /// The panes to draw: the maximized one alone; else the focused one in Single mode; else all.
  public var visibleIDs: [UUID] {
    if let maximizedID { return [maximizedID] }
    if mode == .single { return focusedID.map { [$0] } ?? [] }
    return ids
  }

  /// The least height `count` cells need so none is squeezed below `cellMinimumHeight`: that many
  /// rows, `spacing` between them, and `spacing` of padding above and below.
  public static func minimumHeight(count: Int, cellMinimumHeight: Double, spacing: Double) -> Double {
    let rows = Double(shape(count: count).rows)
    guard rows > 0 else { return 0 }
    return rows * cellMinimumHeight + (rows - 1) * spacing + 2 * spacing
  }

  /// The least width `count` cells need so none is squeezed below `cellMinimumWidth`: that many
  /// columns, `spacing` between them, and `spacing` of padding left and right.
  public static func minimumWidth(count: Int, cellMinimumWidth: Double, spacing: Double) -> Double {
    let columns = Double(shape(count: count).columns)
    guard columns > 0 else { return 0 }
    return columns * cellMinimumWidth + (columns - 1) * spacing + 2 * spacing
  }

  /// Which ways the grid scrolls in `width` × `height` points: along each axis shorter than its
  /// minimum, so no terminal is squeezed below the smallest usable pane.
  public static func scrolls(
    width: Double, height: Double, minimumWidth: Double, minimumHeight: Double
  ) -> (horizontally: Bool, vertically: Bool) {
    (width < minimumWidth, height < minimumHeight)
  }

  /// Columns × rows for `count` cells: 1 → 1×1, 2 → 2×1, 3–4 → 2×2, 5–6 → 3×2, 7–9 → 3×3.
  public static func shape(count: Int) -> (columns: Int, rows: Int) {
    guard count > 0 else { return (0, 0) }
    let columns = Int(Double(count).squareRoot().rounded(.up))
    return (columns, (count + columns - 1) / columns)
  }
}
