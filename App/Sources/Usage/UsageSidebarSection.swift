import SwiftUI
import UsageCore

/// The Usage section (plan §3, S3.1/S3.2), shown in the toolbar Usage button's popover: one row per
/// account the store reports, a Refresh button that shows busy, and an options menu with the opt-in
/// notifications and "Turn Usage Off" (A8). While usage is off it shows only "Show Usage" (Q2). What to
/// show is decided by the tested `UsageSectionModel`; this view lays it out and forwards the controls
/// to the store.
struct UsageSidebarSection: View {
  let usage: UsageStore
  /// A Refresh tap is being served (it may join a probe, or be debounced and return at once).
  @State private var isRefreshRequested = false

  var body: some View {
    // The minute tick only triggers a redraw so countdowns move; its date can be up to 59 s behind,
    // so the model reads the clock itself. State changes (fresh → stale) arrive from the store.
    TimelineView(.everyMinute) { _ in
      let section = UsageSectionModel(
        isEnabled: usage.isEnabled, accounts: usage.accounts, now: Date(), policy: usage.freshnessPolicy)
      VStack(alignment: .leading, spacing: 8) {
        header(section)
        content(section)
      }
      .contextMenu {
        if section.content != .off {
          options(isBusy: isBusy(section))
        }
      }
    }
  }

  private func header(_ section: UsageSectionModel) -> some View {
    HStack(spacing: 6) {
      Text("Usage")
      Spacer(minLength: 0)
      if section.content != .off {
        refreshButton(isBusy: isBusy(section))
        Menu {
          options(isBusy: isBusy(section))
        } label: {
          Image(systemName: "ellipsis.circle")
        }
        // `.borderlessButton` is soft-deprecated on the 27 SDK.
        .menuStyle(.button)
        .buttonStyle(.borderless)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Usage options")
        .accessibilityLabel("Usage options")
      }
    }
    .font(CockpitStyle.sectionHeader)
    .foregroundStyle(.secondary)
  }

  /// Keeps one size whether it shows the arrow or the spinner, so the header never jumps.
  private func refreshButton(isBusy: Bool) -> some View {
    Button(action: refresh) {
      ZStack {
        ProgressView()
          .controlSize(.mini)
          .opacity(isBusy ? 1 : 0)
        Image(systemName: "arrow.clockwise")
          .opacity(isBusy ? 0 : 1)
      }
    }
    .buttonStyle(.borderless)
    .disabled(isBusy)
    .help(isBusy ? "Refreshing usage…" : "Refresh usage")
    .accessibilityLabel(isBusy ? "Refreshing usage" : "Refresh usage")
  }

  @ViewBuilder
  private func options(isBusy: Bool) -> some View {
    Button("Refresh Now", action: refresh)
      .disabled(isBusy)
    UsageAlertsToggle()
    Divider()
    Button("Turn Usage Off") { usage.setEnabled(false) }
  }

  @ViewBuilder
  private func content(_ section: UsageSectionModel) -> some View {
    switch section.content {
    case .off:
      Button("Show Usage") { usage.setEnabled(true) }
        .controlSize(.small)
        .help("Check each account's plan limits every few minutes")
    case .noAccounts:
      Text("No agent accounts on this Mac")
        .font(CockpitStyle.metadata)
        .foregroundStyle(.secondary)
    case .rows(let rows):
      ForEach(rows) { row in
        UsageAccountRow(row: row)
      }
    }
  }

  private func isBusy(_ section: UsageSectionModel) -> Bool {
    section.isRefreshing || isRefreshRequested
  }

  private func refresh() {
    guard !isRefreshRequested else { return }
    isRefreshRequested = true
    Task {
      await usage.refresh()
      isRefreshRequested = false
    }
  }
}
