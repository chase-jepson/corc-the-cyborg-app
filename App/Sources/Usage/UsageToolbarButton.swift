import SwiftUI
import ThemeCoreSwiftUI
import UsageCore

/// Usage as one toolbar item: a gauge symbol and the fullest current window's percent ("61%"), or
/// "Usage" while there are no current numbers. Its popover holds the full usage rows (reset times,
/// Refresh, the options menu). Monochrome unless a window passes 75 % or 90 % (orange, red): System's
/// colors in every theme, as the toolbar is the system's (themes plan A14.1).
struct UsageToolbarButton: View {
  /// Wide enough for an account row's title and its window bars.
  private static let popoverWidth: CGFloat = 300

  let usage: UsageStore
  @State private var isShowingDetails = false

  var body: some View {
    TimelineView(.everyMinute) { _ in
      let section = UsageSectionModel(
        isEnabled: usage.isEnabled, accounts: usage.accounts, now: Date(), policy: usage.freshnessPolicy)
      let peak = section.peak
      Button {
        isShowingDetails = true
      } label: {
        Label {
          Text(peak?.cell.percentText ?? "Usage")
            .monospacedDigit()
        } icon: {
          Image(systemName: Self.gaugeSymbol(fraction: peak?.cell.fraction ?? 0))
        }
      }
      .labelStyle(.titleAndIcon)
      .foregroundStyle(Self.style(for: peak?.cell.tint))
      .help(peak.map { "Usage: \($0.accountTitle), \($0.cell.label) \($0.cell.valueText)" } ?? "Usage")
      .popover(isPresented: $isShowingDetails, arrowEdge: .bottom) {
        UsageSidebarSection(usage: usage)
          .padding()
          .frame(width: Self.popoverWidth)
      }
    }
  }

  /// A gauge whose needle roughly follows the fraction.
  static func gaugeSymbol(fraction: Double) -> String {
    let percent: Int =
      switch fraction {
      case ..<0.17: 0
      case ..<0.42: 33
      case ..<0.59: 50
      case ..<0.84: 67
      default: 100
      }
    return "gauge.with.dots.needle.\(percent)percent"
  }

  private static func style(for tint: UsageTint?) -> AnyShapeStyle {
    switch tint {
    case .critical: AnyShapeStyle(SystemRoleStyle(.errorText))
    case .warning: AnyShapeStyle(SystemRoleStyle(.warning))
    default: AnyShapeStyle(.primary)
    }
  }
}
