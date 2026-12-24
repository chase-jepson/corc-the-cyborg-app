import CommandOSShell
import PlaybookCore
import SwiftUI
import ThemeCoreSwiftUI

/// A playbook's runs, newest first, skipped slots included (plan §3.11), and the selected run's
/// outcome, findings and report below them. Reloads when the row's latest run changes.
struct PlaybookRunsSection: View {
  /// Runs listed before Show All.
  private static let shortListLength = 8

  let playbooks: any PlaybooksProviding
  let row: PlaybookRow
  let project: ProjectContext
  /// What the section says before the first run (`PlaybookControlState.noRunsLine`).
  let noRunsLine: String
  @Binding var runSelection: PlaybookRunRef?
  let routes: PlaybookRoutes
  let onFailure: (String) -> Void
  /// nil while loading.
  @State private var runs: [PlaybookRunSummary]?
  @State private var loadError: String?
  @State private var isShowingAll = false

  // The theme's text colors go on this view's own parts, never around the run detail below: that
  // modifier branches on the theme, and the run detail keeps @State (themes plan A14.2).
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Runs")
        .font(.headline)
        .cockpitContentForeground()
      if let runs, loadError == nil, !runs.isEmpty {
        history(runs)
          .cockpitContentForeground()
        if let selected = shownRun(in: runs) {
          Divider()
          PlaybookRunDetailView(
            playbooks: playbooks, summary: selected, project: project, routes: routes, onFailure: onFailure)
            .id(selected.run)
        }
      } else {
        status
          .cockpitContentForeground()
      }
    }
    .task(id: Reload(key: row.key, lastRun: row.lastRun)) { await load() }
  }

  /// Loading, no runs, or why they can't be read.
  @ViewBuilder
  private var status: some View {
    if let loadError {
      PlaybookNoteLine(note: PlaybookNote(.problem, "The runs can't be read: \(loadError)"))
    } else if runs == nil {
      ProgressView()
        .controlSize(.small)
    } else {
      Text(noRunsLine)
        .foregroundStyle(.secondary)
    }
  }

  /// The run shown: the one clicked or shown last, while it is listed (`PlaybookRunPick`).
  private func shownRun(in runs: [PlaybookRunSummary]) -> PlaybookRunSummary? {
    let pinned = runSelection?.playbook == row.key ? runSelection : nil
    let shown = PlaybookRunPick.shown(in: runs.map(\.run), pinned: pinned)
    return runs.first { $0.run == shown }
  }

  private func history(_ runs: [PlaybookRunSummary]) -> some View {
    let shown = isShowingAll ? runs : Array(runs.prefix(Self.shortListLength))
    let selectedID = shownRun(in: runs)?.id
    return VStack(alignment: .leading, spacing: 2) {
      TimelineView(.everyMinute) { context in
        VStack(alignment: .leading, spacing: 2) {
          ForEach(shown) { run in
            PlaybookRunRow(run: run, now: context.date, isSelected: run.id == selectedID) { runSelection = run.run }
          }
        }
      }
      if runs.count > shown.count {
        Button("Show All \(runs.count) Runs") { isShowingAll = true }
          .buttonStyle(.cockpitBorderless)
          .padding(.leading, 8)
      }
    }
  }

  private func load() async {
    do {
      let runs = try await playbooks.runs(of: row.key)
      self.runs = runs
      loadError = nil
      // Pin the run now shown, so a newer run replaces it only on a click.
      let pinned = runSelection?.playbook == row.key ? runSelection : nil
      if let shown = PlaybookRunPick.shown(in: runs.map(\.run), pinned: pinned), shown != runSelection {
        runSelection = shown
      }
    } catch {
      loadError = error.localizedDescription
    }
  }

  private struct Reload: Equatable {
    let key: PlaybookKey
    let lastRun: PlaybookRunSummary?
  }
}

/// One run in the history: when, what started it, how it ended. The dot marks an unread report.
private struct PlaybookRunRow: View {
  let run: PlaybookRunSummary
  let now: Date
  let isSelected: Bool
  let onSelect: () -> Void

  var body: some View {
    Button(action: onSelect) {
      HStack(spacing: 8) {
        Circle()
          .fill(ThemeRoleStyle(.accent))
          .frame(width: 6, height: 6)
          .opacity(run.isUnread ? 1 : 0)
          .accessibilityHidden(true)
        Text(PlaybookTimeText().runTime(run.startedAt, now: now))
          .monospacedDigit()
          .lineLimit(1)
        Text(run.trigger == .scheduled ? "Scheduled" : "Run Now")
          .foregroundStyle(.secondary)
          .lineLimit(1)
        Spacer(minLength: 8)
        Text(run.outcome?.shortText ?? "Running")
          .foregroundStyle(outcomeStyle)
          .lineLimit(1)
          .truncationMode(.tail)
      }
      .padding(.horizontal, 8)
      .padding(.vertical, 4)
      .contentShape(Rectangle())
      .background(
        isSelected ? AnyShapeStyle(ThemeRoleStyle(.subtleFill)) : AnyShapeStyle(Color.clear),
        in: RoundedRectangle(cornerRadius: 6))
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(isSelected ? .isSelected : [])
    .accessibilityValue(run.isUnread ? "Unread" : "")
  }

  /// The outcome's color on the window background; plain text on the selected row's fill, where the
  /// status colors are not measured (ThemeContrast).
  private var outcomeStyle: AnyShapeStyle {
    guard !isSelected else { return AnyShapeStyle(ThemeRoleStyle(.text)) }
    return (run.outcome?.tone ?? .active).style(in: .content)
  }
}
