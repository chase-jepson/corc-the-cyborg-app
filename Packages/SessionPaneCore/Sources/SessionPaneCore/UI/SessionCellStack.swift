import SwiftUI

/// A grid cell's stack — its header, its one automation banner, its terminal — layout only, tested in
/// `SessionCellStackLayoutTests` (review-f1 M1).
///
/// - The header never moves: the stack is top-aligned in the cell, and clipped to the cell AFTER the
///   cell's frame, so nothing it holds draws over a neighbor or takes its clicks.
/// - The banner shows in full while the cell still keeps `terminalKeepHeight` for the terminal (two rows
///   and the border inset). In a cell too short for that it shows compact: one line, the first button,
///   the rest in a menu. A copy of the full form, never shown, measures its height at the cell's width.
public struct SessionCellStack<Header: View, Terminal: View>: View {
  private let banner: SessionCellBannerContent?
  private let minimumHeight: CGFloat
  private let terminalKeepHeight: CGFloat
  private let onBannerButton: (Int) -> Void
  private let header: Header
  private let terminal: Terminal

  /// The cell's height, and the full banner's at the cell's width; until measured, the full form shows.
  @State private var height = CGFloat.infinity
  @State private var fullBannerHeight: CGFloat = 0

  public init(
    banner: SessionCellBannerContent?, minimumHeight: CGFloat, terminalKeepHeight: CGFloat,
    onBannerButton: @escaping (Int) -> Void, @ViewBuilder header: () -> Header, @ViewBuilder terminal: () -> Terminal
  ) {
    self.banner = banner
    self.minimumHeight = minimumHeight
    self.terminalKeepHeight = terminalKeepHeight
    self.onBannerButton = onBannerButton
    self.header = header()
    self.terminal = terminal()
  }

  public var body: some View {
    VStack(spacing: 0) {
      header
        .anchorPreference(key: SessionCellStackHeaderBoundsKey.self, value: .bounds) { $0 }
      if let banner {
        SessionCellBanner(banner, isCompact: isBannerCompact, onButton: onBannerButton)
          .fixedSize(horizontal: false, vertical: true)
          .anchorPreference(key: SessionCellStackBannerBoundsKey.self, value: .bounds) { $0 }
      }
      terminal
        .frame(minHeight: 0, maxHeight: .infinity)
        .anchorPreference(key: SessionCellStackTerminalBoundsKey.self, value: .bounds) { $0 }
    }
    // minWidth 0: a cell takes its share of the pane, never more (its header truncates instead).
    .frame(minWidth: 0, maxWidth: .infinity, minHeight: minimumHeight, maxHeight: .infinity, alignment: .top)
    .background(alignment: .top) { fullBannerMeasure }
    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
    .clipShape(RoundedRectangle(cornerRadius: 4))
  }

  /// Compact when header + the full banner + the terminal's keep do not fit the cell.
  private var isBannerCompact: Bool {
    SessionCellHeaderMetrics.height + fullBannerHeight + terminalKeepHeight > height
  }

  /// The full banner at the cell's width, never shown: its height decides the form.
  @ViewBuilder
  private var fullBannerMeasure: some View {
    if let banner {
      SessionCellBanner(banner, onButton: { _ in })
        .fixedSize(horizontal: false, vertical: true)
        .hidden()
        .accessibilityHidden(true)
        .allowsHitTesting(false)
        // It reports nothing: the shown banner's form and buttons are the ones that count.
        .transformPreference(SessionCellBannerFormKey.self) { $0 = nil }
        .transformPreference(SessionCellBannerButtonBoundsKey.self) { $0 = [] }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { fullBannerHeight = $0 }
    }
  }
}

/// The header's bounds in the stack, read by the layout test.
struct SessionCellStackHeaderBoundsKey: PreferenceKey {
  static var defaultValue: Anchor<CGRect>? { nil }

  static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
    value = value ?? nextValue()
  }
}

/// The shown banner's bounds in the stack, read by the layout test.
struct SessionCellStackBannerBoundsKey: PreferenceKey {
  static var defaultValue: Anchor<CGRect>? { nil }

  static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
    value = value ?? nextValue()
  }
}

/// The terminal's bounds in the stack, read by the layout test.
struct SessionCellStackTerminalBoundsKey: PreferenceKey {
  static var defaultValue: Anchor<CGRect>? { nil }

  static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
    value = value ?? nextValue()
  }
}
