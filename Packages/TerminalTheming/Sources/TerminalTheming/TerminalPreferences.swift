import AppKit
import Observation
import SettingsCore
import SwiftTerm

/// Settings ▸ Terminal as the panes use it (settings plan SH2, A6/A7). The one source of the pane font
/// and its character cell — new panes are made with it, live panes change to it, and the grid's layout
/// reads the cell from it — and of what a new pane starts with.
///
/// It follows ONLY the terminal keys of the settings store. Any other setting, a reset that leaves the
/// font as it was, and a theme switch never reach a terminal: no resize, so no SIGWINCH to a running
/// agent. A font change resizes every live pane, once.
@MainActor
@Observable
public final class TerminalPreferences {
  /// The font every pane draws with.
  public private(set) var font: NSFont
  /// One character cell of `font`. Changes only with the font.
  public private(set) var cellSize: CGSize

  @ObservationIgnored private let settings: SettingsStore
  /// The fewest columns and rows a live pane's view may have (`PaneSize.smallestUsable` in the app).
  @ObservationIgnored private let minimumColumns: Int
  @ObservationIgnored private let minimumRows: Int
  @ObservationIgnored private let resolveFont: @MainActor (TerminalFontSetting, CGFloat) -> NSFont
  /// Kept from the store's callbacks, so making a pane never reads (and never observes) the store.
  @ObservationIgnored private var scrollbackLines: Int
  @ObservationIgnored private var optionIsMeta: Bool
  @ObservationIgnored private var liveViews: () -> [TerminalView] = { [] }

  /// `minimumColumns` × `minimumRows` is the smallest size a live pane may be given; `resolveFont` turns
  /// the font setting and size into a font (tests pass a fixed one).
  public init(
    settings: SettingsStore, minimumColumns: Int, minimumRows: Int,
    resolveFont: @escaping @MainActor (TerminalFontSetting, CGFloat) -> NSFont = TerminalFontResolver.installedFont(for:size:)
  ) {
    self.settings = settings
    self.minimumColumns = minimumColumns
    self.minimumRows = minimumRows
    self.resolveFont = resolveFont
    let font = resolveFont(settings.terminalFont, CGFloat(settings.terminalFontSize))
    self.font = font
    cellSize = TerminalFontResolver.cellSize(of: font)
    scrollbackLines = settings.terminalScrollbackLines
    optionIsMeta = settings.terminalOptionKey == .meta
    settings.onChange(of: [.terminalFontFamily, .terminalFontSize]) { [weak self] _ in self?.followFont() }
    settings.onChange(of: [.terminalScrollbackLines]) { [weak self] _ in self?.followScrollback() }
    settings.onChange(of: [.terminalOptionKey]) { [weak self] _ in
      guard let self else { return }
      optionIsMeta = self.settings.terminalOptionKey == .meta
    }
  }

  /// The live panes' views, which font and scrollback changes reach as they happen.
  public func follow(liveViews: @escaping () -> [TerminalView]) {
    self.liveViews = liveViews
  }

  /// A new pane's terminal: the current font, scrollback and Option key (A7: the Option setting reaches
  /// new panes only, never a pane's own ⌥⌘O state). `cells`: what its terminal holds until it has a frame, when the view
  /// comes before any host does (#89: its PTY's size, so it reads what the CLI drew for that size). A size under the
  /// smallest usable one is no pane's size, and is ignored. No frame and no delegate yet: nothing here can resize the PTY.
  public func makeTerminalView(cells: (columns: Int, rows: Int)? = nil) -> TerminalView {
    var options = TerminalOptions(scrollback: scrollbackLines)
    if let cells, cells.columns >= minimumColumns, cells.rows >= minimumRows {
      options.cols = cells.columns
      options.rows = cells.rows
    }
    let view = TerminalView(frame: .zero, font: font, options: options)
    view.optionAsMetaKey = optionIsMeta
    return view
  }

  /// A6: a live pane's scrollback only grows. A smaller setting reaches new panes; a running session
  /// never loses lines it already holds. nil keeps the pane's current size.
  public nonisolated static func liveScrollback(current: Int, requested: Int) -> Int? {
    requested > current ? requested : nil
  }

  private func followFont() {
    let next = resolveFont(settings.terminalFont, CGFloat(settings.terminalFontSize))
    if !Self.isSame(next, font) {
      font = next
      let cell = TerminalFontResolver.cellSize(of: next)
      if cell != cellSize { cellSize = cell }
    }
    let minimum = Self.smallestFrame(cell: cellSize, columns: minimumColumns, rows: minimumRows)
    for view in liveViews() {
      Self.setFont(font, on: view, minimumFrame: minimum)
    }
  }

  private func followScrollback() {
    scrollbackLines = settings.terminalScrollbackLines
    for view in liveViews() {
      if let lines = Self.liveScrollback(current: view.getTerminal().options.scrollback, requested: scrollbackLines) {
        view.changeScrollback(lines)
      }
    }
  }

  /// Puts `font` on a live pane's view without touching what its program set. SwiftTerm's font setter
  /// resizes a view that has a frame — even to the size it has — and soft-resets it (DECSTR): a hidden
  /// cursor shows, autowrap comes back on, keypad and cursor keys turn normal, and the saved cursor and
  /// the colors the program set are lost. With no frame it only measures the new cell. So the font goes
  /// on at zero size and the frame comes back after it: one resize, counted with the scroller's room as
  /// every layout change is. A view that already has the font is left alone.
  ///
  /// The frame never comes back smaller than `minimumFrame`, the smallest usable size at the new font. A
  /// larger font in a narrow pane would otherwise squeeze the terminal under it, a size the child never
  /// hears (`ResizeDebouncer`), so the child would draw for more columns than the view shows. The host
  /// clips the rest, as for any squeezed pane, until it has room.
  static func setFont(_ font: NSFont, on view: TerminalView, minimumFrame: CGSize) {
    guard !isSame(view.font, font) else { return }
    let size = view.frame.size
    view.setFrameSize(.zero)
    view.font = font
    guard size != .zero else { return }
    view.setFrameSize(NSSize(width: max(size.width, minimumFrame.width), height: max(size.height, minimumFrame.height)))
  }

  /// The smallest frame that holds `columns` × `rows` cells of `cell`, with room for the widest scroller
  /// SwiftTerm may reserve — the rule `PaneHostView.placeTerminal` holds a squeezed pane to.
  static func smallestFrame(cell: CGSize, columns: Int, rows: Int) -> CGSize {
    let reserve = NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy)
    return CGSize(width: cell.width * CGFloat(columns) + reserve, height: cell.height * CGFloat(rows))
  }

  private static func isSame(_ one: NSFont, _ other: NSFont) -> Bool {
    one.fontName == other.fontName && one.pointSize == other.pointSize
  }
}
