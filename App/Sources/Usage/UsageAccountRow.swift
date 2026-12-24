import SwiftUI
import UsageCore
import ThemeCore
import ThemeCoreSwiftUI

/// One account in the toolbar's Usage popover: its title, then a thin bar per window the plan has
/// (`5h 42% (2h10m)`, `Week 61% (3d)`), or one line of text where numbers must not show. Everything
/// it displays comes from the tested `UsageRowModel`; this view only lays it out.
struct UsageAccountRow: View {
  let row: UsageRowModel

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      HStack(spacing: 4) {
        Text(row.title)
          .font(CockpitStyle.row)
          .lineLimit(1)
          .truncationMode(.tail)
        Spacer(minLength: 0)
        if row.isRefreshing {
          ProgressView()
            .controlSize(.mini)
        }
      }
      switch row.content {
      case .windows(let cells):
        windows(cells)
        if let note = row.note {
          Text(note)
            .font(CockpitStyle.finePrint)
            .foregroundStyle(.secondary)
        }
      case .message(let text):
        Text(text)
          .font(CockpitStyle.metadata)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
    .foregroundStyle(row.isStale ? .secondary : .primary)
    .help(row.detail.joined(separator: "\n"))
    .accessibilityElement(children: .combine)
    .accessibilityLabel(row.summary)
  }

  /// One grid row per window, so the bars line up whatever the labels' widths.
  private func windows(_ cells: [UsageWindowCell]) -> some View {
    Grid(alignment: .leading, horizontalSpacing: 6, verticalSpacing: 3) {
      ForEach(cells, id: \.label) { cell in
        GridRow {
          Text(cell.label)
          UsageBar(fraction: cell.fraction, tint: cell.tint)
          Text(cell.valueText)
            .monospacedDigit()
            .lineLimit(1)
            .fixedSize()
            .gridColumnAlignment(.trailing)
        }
      }
    }
    .font(CockpitStyle.finePrint)
  }
}

/// A thin capsule filled to the consumed fraction. It takes the width its grid column leaves.
private struct UsageBar: View {
  private static let height: CGFloat = 4
  private static let minimumWidth: CGFloat = 24

  let fraction: Double
  let tint: UsageTint

  var body: some View {
    Capsule()
      .fill(ThemeRoleStyle(.barTrack))
      .overlay(alignment: .leading) {
        GeometryReader { proxy in
          Capsule()
            .fill(ThemeRoleStyle(tint.role))
            .frame(width: proxy.size.width * fraction)
        }
      }
      .frame(minWidth: Self.minimumWidth, maxWidth: .infinity)
      .frame(height: Self.height)
      .accessibilityHidden(true)
  }
}

extension UsageTint {
  /// Amber at 75 %, red at 90 %; a stale reading is grey whatever its level (System: accent, orange,
  /// red, `Color.secondary`; a named theme: its success, warning and critical colors, and muted).
  var role: ThemeRole {
    switch self {
    case .normal: .usageNormal
    case .warning: .warning
    case .critical: .criticalFill
    case .muted: .idle
    }
  }
}
