import PlaybookCore
import SwiftUI
import ThemeCore
import ThemeCoreSwiftUI

/// Which layer a Playbooks status color is drawn in (themes plan A14.1): the sidebar is the system's
/// in every theme, the detail pane is content and takes the theme's colors.
enum PlaybookLayer {
  case navigation
  case content
}

extension PlaybookTone {
  private var role: ThemeRole {
    switch self {
    case .active: .success
    case .attention: .warning
    case .problem: .errorText
    case .neutral: .secondaryText
    }
  }

  func style(in layer: PlaybookLayer) -> AnyShapeStyle {
    switch layer {
    case .navigation: AnyShapeStyle(SystemRoleStyle(role))
    case .content: AnyShapeStyle(ThemeRoleStyle(role))
    }
  }
}

/// A small status label: a playbook's chip ("Running 3:12"), a finding's severity. In the content
/// layer it is a colored capsule. In the sidebar, which the system draws (vibrancy, the selection), it
/// is a colored dot beside plain secondary text, so the words stay readable on any row.
struct PlaybookChipView: View {
  let text: String
  let tone: PlaybookTone
  let layer: PlaybookLayer
  @Environment(\.backgroundProminence) private var prominence

  var body: some View {
    // `layer` is fixed at each call site, so this never flips at runtime.
    switch layer {
    case .navigation:
      HStack(spacing: 4) {
        Circle()
          .fill(tone.style(in: .navigation))
          .frame(width: 6, height: 6)
          .accessibilityHidden(true)
        label
          .foregroundStyle(prominence == .increased ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
      }
    case .content:
      let style = tone.style(in: .content)
      label
        .padding(.horizontal, 6)
        .padding(.vertical, 1)
        .foregroundStyle(style)
        .overlay(Capsule().strokeBorder(style, lineWidth: 1).opacity(0.55))
    }
  }

  private var label: some View {
    Text(text)
      .font(.caption.weight(.medium))
      .monospacedDigit()
      .lineLimit(1)
      .fixedSize()
  }
}

/// The playbook chip, with a running audit's elapsed time ticking once a second ("Running 3:12").
/// Only a running chip ticks.
struct PlaybookStateChip: View {
  let chip: PlaybookChip
  let runningSince: Date?
  let layer: PlaybookLayer

  var body: some View {
    TimelineView(ElapsedSchedule(since: chip == .running ? runningSince : nil)) { context in
      PlaybookChipView(
        text: chip.label(elapsed: runningSince.map { context.date.timeIntervalSince($0) }),
        tone: chip.tone, layer: layer)
    }
  }
}

/// Once a second from `since` while a run is in flight; a single entry otherwise.
private struct ElapsedSchedule: TimelineSchedule {
  let since: Date?

  func entries(from startDate: Date, mode: TimelineScheduleMode) -> AnySequence<Date> {
    guard let since else { return AnySequence([startDate]) }
    return AnySequence(PeriodicTimelineSchedule(from: since, by: 1).entries(from: startDate, mode: mode))
  }
}
