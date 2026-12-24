import PlaybookCore
import SwiftUI

/// The Playbooks window's sidebar (plan §3.11): playbooks grouped by project, the open project first,
/// then recents order. System-owned in every theme (themes plan A14.1): no theme colors, no fills.
struct PlaybooksSidebar: View {
  let groups: [PlaybookProjectGroup]
  @Binding var selection: PlaybookRow.ID?

  var body: some View {
    List(selection: $selection) {
      ForEach(groups) { group in
        Section {
          if group.playbooks.isEmpty, let limit = group.limit {
            Text(PlaybookLimitText.short(limit))
              .font(.caption)
              .foregroundStyle(.secondary)
          }
          ForEach(group.playbooks) { row in
            PlaybookSidebarRow(row: row, isReadOnly: group.limit == .copyOfListedRepository)
              .tag(row.id)
          }
        } header: {
          Text(group.project.name)
        }
      }
    }
    .listStyle(.sidebar)
  }
}

/// One playbook: name and chip, next run, last result (plan §3.11). The dot marks an unread run.
private struct PlaybookSidebarRow: View {
  let row: PlaybookRow
  let isReadOnly: Bool

  var body: some View {
    TimelineView(.everyMinute) { context in
      VStack(alignment: .leading, spacing: 2) {
        HStack(spacing: 5) {
          Circle()
            .fill(.tint)
            .frame(width: 6, height: 6)
            .opacity(row.lastRun?.isUnread == true ? 1 : 0)
            .accessibilityHidden(true)
          Text(row.displayName)
            .lineLimit(1)
            .truncationMode(.tail)
          Spacer(minLength: 4)
          PlaybookStateChip(chip: row.chip, runningSince: row.runningSince, layer: .navigation)
        }
        Group {
          Text(nextRunLine(now: context.date))
          Text(lastResultLine)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .truncationMode(.tail)
        .padding(.leading, 11)
      }
      .padding(.vertical, 2)
    }
    .accessibilityElement(children: .combine)
    .accessibilityValue(row.lastRun?.isUnread == true ? "Unread results" : "")
  }

  /// "Next run tomorrow at 08:00", or the schedule when no run is due.
  private func nextRunLine(now: Date) -> String {
    if isReadOnly { return "Read-only copy" }
    if let nextRun = row.nextRun { return PlaybookTimeText().nextRun(nextRun, now: now) }
    if let definition = row.definition { return definition.schedule.displayText }
    return row.chip == .missing ? "Its folder is gone" : row.problem.map(PlaybookAgentText.line) ?? "PLAYBOOK.md can't be read"
  }

  private var lastResultLine: String {
    PlaybookStatusText.rowRunLine(isQueued: row.isQueued, hasRun: row.lastRun != nil, newestOutcome: row.lastRun?.outcome)
  }
}

extension PlaybookRow {
  /// The header's name, cleaned (`PlaybookDefinition.shownName`), or the folder name when the file
  /// can't be read (a folder name is `[a-z0-9-]`).
  var displayName: String { definition?.shownName ?? key.id }
}

/// Why a project's playbooks can't run as usual, in words.
enum PlaybookLimitText {
  static func short(_ limit: PlaybookProjectLimit) -> String {
    switch limit {
    case .notInGitRepository: "Not in a Git repository"
    case .copyOfListedRepository: "A copy of a listed repository"
    case .unreadable: "The playbooks folder can't be read"
    // Never shown today: only an empty group shows this line, and an empty unsupported group is hidden.
    case .unsupportedRepository: "Corc can't copy this repository"
    }
  }

  static func full(_ limit: PlaybookProjectLimit) -> String {
    switch limit {
    case .notInGitRepository:
      "This project is not in a Git repository. A run needs its own copy of the repository, so its playbooks cannot run."
    case .copyOfListedRepository:
      "This folder is a copy of a repository listed above, so its playbooks are read-only here. A run always uses the main folder's playbook."
    case .unreadable(let reason):
      PlaybookStatusText.unreadableFolder(reason)
    case .unsupportedRepository(let kind):
      PlaybookStatusText.unsupportedRepository(kind)
    }
  }

  static func block(_ limit: PlaybookProjectLimit?) -> PlaybookControlBlock? {
    switch limit {
    case .notInGitRepository: .notInGitRepository
    case .copyOfListedRepository: .readOnlyCopy
    case .unreadable: .folderUnreadable
    case .unsupportedRepository: .unsupportedRepository
    case nil: nil
    }
  }
}
